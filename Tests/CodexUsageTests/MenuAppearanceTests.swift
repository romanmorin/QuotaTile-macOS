import XCTest
import AppKit
import CodexCore
@testable import CodexUsage

@MainActor final class MenuAppearanceTests: XCTestCase {
    private func defaults() throws -> UserDefaults {
        let name = "CodexUsage.AppearanceTests." + UUID().uuidString
        let value = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { value.removePersistentDomain(forName: name) }
        return value
    }
    func testPersistenceValidationAndAppearanceOnlyReset() throws {
        let defaults = try defaults()
        defaults.set(15, forKey: "refreshMinutes"); defaults.set(false, forKey: "showIcon")
        let value = MenuAppearance(defaults: defaults)
        XCTAssertEqual(value.iconSize, 12); XCTAssertEqual(value.textSize, 12)
        XCTAssertNil(value.iconColor); XCTAssertNil(value.textColor)
        XCTAssertEqual(value.symbol, .diamond)
        value.setIconSize(100); value.setTextSize(-1)
        value.setIconColor(MenuColor(red: 0.8, green: 0.1, blue: 0.2))
        value.setTextColor(MenuColor(red: 0.2, green: 0.5, blue: 0.9))
        value.setSymbol(.chart)
        let restored = MenuAppearance(defaults: defaults)
        XCTAssertEqual(restored.iconSize, 18); XCTAssertEqual(restored.textSize, 11)
        XCTAssertEqual(restored.iconColor, value.iconColor); XCTAssertEqual(restored.textColor, value.textColor)
        XCTAssertNotEqual(restored.iconColor, restored.textColor)
        XCTAssertEqual(restored.symbol, .chart)
        restored.reset()
        XCTAssertEqual(restored.iconSize, 12); XCTAssertEqual(restored.textSize, 12)
        XCTAssertNil(restored.iconColor); XCTAssertNil(restored.textColor)
        XCTAssertEqual(restored.symbol, .diamond)
        XCTAssertEqual(defaults.integer(forKey: "refreshMinutes"), 15)
        XCTAssertEqual(defaults.bool(forKey: "showIcon"), false)
        for key in MenuAppearance.keys { XCTAssertNil(defaults.object(forKey: key)) }
        for bad in ["large" as Any, true, Double.nan, Double.infinity] {
            defaults.set(bad, forKey: "menuIconSize"); defaults.set(bad, forKey: "menuTextSize")
            XCTAssertEqual(MenuAppearance(defaults: defaults).iconSize, 12)
            XCTAssertEqual(MenuAppearance(defaults: defaults).textSize, 12)
        }
        defaults.set(Data(#"{"red":2,"green":0,"blue":0}"#.utf8), forKey: "menuIconColor")
        defaults.set(Data("malformed".utf8), forKey: "menuTextColor")
        XCTAssertNil(MenuAppearance(defaults: defaults).iconColor)
        XCTAssertNil(MenuAppearance(defaults: defaults).textColor)
        for bad in ["obsolete-symbol" as Any, true, 7, Data("diamond".utf8)] {
            defaults.set(bad, forKey: "menuSymbol")
            XCTAssertEqual(MenuAppearance(defaults: defaults).symbol, .diamond)
        }
    }
    func testActualFontsAtAllSupportedExtremesAndIndependentSystemOverrides() throws {
        let value = MenuAppearance(defaults: try defaults())
        value.setIconColor(MenuColor(red: 1, green: 0, blue: 0))
        value.setTextColor(MenuColor(red: 0, green: 0, blue: 1))
        XCTAssertEqual(MenuRenderer.icon(value, systemOverride: false)?.isTemplate, false)
        XCTAssertEqual(MenuRenderer.icon(value, systemOverride: true)?.isTemplate, true)
        XCTAssertEqual(MenuRenderer.textColor(value, systemOverride: false), value.textColor?.native)
        XCTAssertEqual(MenuRenderer.textColor(value, systemOverride: true), .labelColor)
        XCTAssertNotNil(value.iconColor); XCTAssertNotNil(value.textColor)
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        defer { NSStatusBar.system.removeStatusItem(item) }
        let button = try XCTUnwrap(item.button)
        var maximum: CGFloat = 0
        for locale in ["en_US", "de_DE", "ru_RU", "ar"] {
            for percentage in [0.0, 9, 99, 100] {
                for count in [1, 2] {
                    let title = Array(repeating: UsageFormatting.percent(percentage, locale: Locale(identifier: locale)), count: count).joined(separator: " · ")
                    for symbol in MenuSymbol.allCases {
                        value.setSymbol(symbol)
                        for iconSize: CGFloat in [12, 14, 18] {
                            value.setIconSize(iconSize)
                            for textSize: CGFloat in [11, 12, 13, 16] {
                                value.setTextSize(textSize)
                                for showIcon in [true, false] {
                                    for system in [true, false] {
                                        MenuRenderer.update(item, title: title, showIcon: showIcon, appearance: value, systemOverride: system)
                                        let cell = try XCTUnwrap(button.cell)
                                        let width = item.length
                                        let bounds = button.bounds
                                        let titleRect = cell.titleRect(forBounds: bounds)
                                        let naturalBounds = NSRect(x: 0, y: 0, width: cell.cellSize.width, height: bounds.height)
                                        XCTAssertLessThanOrEqual(width, 160, "\(locale), \(title), icon \(iconSize), text \(textSize), shown \(showIcon): \(width)")
                                        XCTAssertGreaterThanOrEqual(width, NSStatusBar.system.thickness)
                                        XCTAssertEqual(bounds.width, width, accuracy: 0.1)
                                        XCTAssertGreaterThanOrEqual(titleRect.minX, bounds.minX)
                                        XCTAssertLessThanOrEqual(titleRect.maxX, bounds.maxX)
                                        XCTAssertEqual(titleRect.size, cell.titleRect(forBounds: naturalBounds).size, "Keep the complete native title")
                                        XCTAssertGreaterThanOrEqual(titleRect.width, ceil(button.attributedTitle.size().width), "Full title must fit")
                                        var contentRect = titleRect
                                        XCTAssertEqual(button.attributedTitle.attribute(.font, at: 0, effectiveRange: nil) as? NSFont,
                                                       NSFont.monospacedDigitSystemFont(ofSize: textSize, weight: .regular))
                                        if showIcon {
                                            let image = try XCTUnwrap(button.image)
                                            XCTAssertEqual(image.isTemplate, system)
                                            let configured = try XCTUnwrap(NSImage(systemSymbolName: symbol.rawValue, accessibilityDescription: nil)?
                                                .withSymbolConfiguration(.init(pointSize: iconSize, weight: .regular)))
                                            XCTAssertEqual(image.size, configured.size, "Preserve symbol proportions")
                                            let imageRect = cell.imageRect(forBounds: bounds)
                                            XCTAssertEqual(imageRect.size, cell.imageRect(forBounds: naturalBounds).size, "Keep the complete native image")
                                            XCTAssertGreaterThanOrEqual(imageRect.minX, bounds.minX)
                                            XCTAssertLessThanOrEqual(imageRect.maxX, titleRect.minX)
                                            contentRect = contentRect.union(imageRect)
                                        } else { XCTAssertNil(button.image) }
                                        if contentRect.width >= NSStatusBar.system.thickness {
                                            XCTAssertLessThan(width - contentRect.width, 1.01, "Only point rounding may remain outside the content")
                                        }
                                        maximum = max(maximum, width)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        print("MENU maximum measured width: \(maximum) pt")
    }
    func testNewTwelvePointDefaultsPreservePreviouslySavedSizes() throws {
        let defaults = try defaults()
        defaults.set(14, forKey: "menuIconSize")
        defaults.set(13, forKey: "menuTextSize")
        defaults.set(MenuSymbol.cycle.rawValue, forKey: "menuSymbol")
        defaults.set(false, forKey: "showIcon")
        let saved = MenuAppearance(defaults: defaults)
        XCTAssertEqual(saved.iconSize, 14); XCTAssertEqual(saved.textSize, 13)
        XCTAssertEqual(saved.symbol, .cycle)
        saved.reset()
        XCTAssertEqual(saved.iconSize, 12); XCTAssertEqual(saved.textSize, 12)
        XCTAssertEqual(MenuAppearance(defaults: defaults).iconSize, 12)
        XCTAssertEqual(MenuAppearance(defaults: defaults).textSize, 12)
        XCTAssertFalse(defaults.bool(forKey: "showIcon"))
    }
    func testNamesOnlyLabelsPreserveEveryStoredSelectionAndAppearancePreference() throws {
        let defaults = try defaults()
        defaults.set(false, forKey: "showIcon")
        defaults.set(18, forKey: "menuIconSize")
        defaults.set(16, forKey: "menuTextSize")
        let colour = try JSONEncoder().encode(MenuColor(red: 0.1, green: 0.2, blue: 0.3))
        defaults.set(colour, forKey: "menuIconColor")
        defaults.set(colour, forKey: "menuTextColor")
        XCTAssertEqual(MenuSymbol.allCases.map(\.rawValue), ["diamond", "gauge.medium", "chart.bar", "hourglass", "circle.dotted"])
        XCTAssertEqual(MenuSymbol.allCases.map(\.title), ["Diamond", "Gauge", "Bars", "Hourglass", "Cycle"])
        for symbol in MenuSymbol.allCases {
            defaults.set(symbol.rawValue, forKey: "menuSymbol")
            let value = MenuAppearance(defaults: defaults)
            XCTAssertEqual(value.symbol, symbol)
            XCTAssertEqual(value.iconSize, 18); XCTAssertEqual(value.textSize, 16)
            XCTAssertEqual(defaults.data(forKey: "menuIconColor"), colour)
            XCTAssertEqual(defaults.data(forKey: "menuTextColor"), colour)
            XCTAssertFalse(defaults.bool(forKey: "showIcon"))
            for language in [AppLanguage.en, .de, .ru] {
                let title = Localizer(language: language).text(symbol.title)
                XCTAssertNotNil(Localizer.translations[language.rawValue]?[symbol.title])
                XCTAssertNil(title.range(of: "^M[1-5]", options: .regularExpression))
                XCTAssertFalse(title.contains("—"))
                for system in [true, false] {
                    XCTAssertEqual(MenuRenderer.icon(value, systemOverride: system, description: title)?.accessibilityDescription, title)
                }
            }
        }
    }
    func testUnavailableStatusUsesNaturalContentWidthAndNativeMinimumHitTarget() throws {
        let value = MenuAppearance(defaults: try defaults())
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        defer { NSStatusBar.system.removeStatusItem(item) }
        let button = try XCTUnwrap(item.button)
        for symbol in MenuSymbol.allCases {
            value.setSymbol(symbol)
            for (iconSize, textSize) in [(12.0, 11.0), (12, 12), (14, 13), (18, 16)] {
                value.setIconSize(iconSize); value.setTextSize(textSize)
                for shown in [true, false] {
                    MenuRenderer.update(item, title: "—", showIcon: shown, appearance: value, systemOverride: true)
                    let cell = try XCTUnwrap(button.cell)
                    let title = cell.titleRect(forBounds: button.bounds)
                    let naturalBounds = NSRect(x: 0, y: 0, width: cell.cellSize.width, height: button.bounds.height)
                    XCTAssertEqual(title.size, cell.titleRect(forBounds: naturalBounds).size)
                    XCTAssertGreaterThanOrEqual(title.width, ceil(button.attributedTitle.size().width))
                    XCTAssertGreaterThanOrEqual(title.minX, 0)
                    XCTAssertLessThanOrEqual(title.maxX, button.bounds.maxX)
                    XCTAssertGreaterThanOrEqual(item.length, NSStatusBar.system.thickness)
                    if shown {
                        let image = cell.imageRect(forBounds: button.bounds)
                        XCTAssertGreaterThanOrEqual(image.minX, 0)
                        XCTAssertLessThanOrEqual(image.maxX, title.minX)
                    }
                }
            }
        }
    }
    func testRestrictionTitlesFitWithLargestMenuTextAndSymbol() async throws {
        let gate = FetchGate()
        let store = try isolatedUsageStore(gate, testCase: self)
        defer { store.shutdown() }
        let appearance = MenuAppearance(defaults: try defaults())
        appearance.setIconSize(18)
        let icon = try MenuSymbol.allCases.map { symbol in
            appearance.setSymbol(symbol)
            return try XCTUnwrap(MenuRenderer.icon(appearance, systemOverride: true)).size.width
        }.max() ?? 0
        let font = NSFont.monospacedDigitSystemFont(ofSize: 16, weight: .regular)
        for (allowed, cap) in [(false, false), (true, true), (false, true)] {
            let json = #"{"ordinaryUsageAllowed":\#(allowed),"rateLimits":{"spendControlReached":\#(cap)}}"#
            store.refresh()
            await gate.waitForStart()
            await gate.finish(.success(try UsageStoreTests().snapshot(usageJSON: json)))
            await store.waitForRefresh()
            for language in AppLanguage.allCases.filter({ $0 != .system }) {
                store.language = language
                let width = (store.menuTitle as NSString).size(withAttributes: [.font: font]).width
                XCTAssertLessThanOrEqual(ceil(width) + ceil(icon) + 8, 160, store.menuTitle)
            }
        }
    }

    func testUnavailableMetadataAndMissingPercentagesUseSystemColours() async throws {
        let gate = FetchGate(); let store = try isolatedUsageStore(gate, testCase: self)
        defer { store.shutdown() }
        for json in [#"{"rateLimitResetCredits":{"availableCount":2}}"#,
                     #"{"rateLimits":{"primary":{"windowDurationMins":300}}}"#,
                     #"{"rateLimits":{"primary":{"usedPercent":-20,"windowDurationMins":300}}}"#,
                     #"{"rateLimits":{"primary":{"usedPercent":130,"windowDurationMins":300}}}"#,
                     #"{"rateLimits":{"primary":{"usedPercent":0,"windowDurationMins":300}}}"#] {
            store.refresh(); await gate.waitForStart()
            await gate.finish(.success(try UsageStoreTests().snapshot(usageJSON: json))); await store.waitForRefresh()
            XCTAssertNotNil(store.visibleSnapshot)
            let unavailable = !json.contains("usedPercent") || json.contains("-20") || json.contains("130")
            XCTAssertEqual(MenuRenderer.requiresSystemColors(store: store, highlighted: false, increasedContrast: false), unavailable)
            XCTAssertTrue(MenuRenderer.requiresSystemColors(store: store, highlighted: true, increasedContrast: false))
            XCTAssertTrue(MenuRenderer.requiresSystemColors(store: store, highlighted: false, increasedContrast: true))
        }
    }
    func testAppearanceDisclosureAndPagingDoNotFetchRescheduleOrPresent() async throws {
        let gate = FetchGate(); let store = try isolatedUsageStore(gate, testCase: self)
        store.touchBarEnabled = true
        let presenter = FakeTouchBarPresenter()
        let bar = UsageTouchBarController(store: store, presenter: presenter, workspace: nil)
        defer { bar.shutdown(); store.shutdown() }
        store.refresh(); await gate.waitForStart()
        await gate.finish(.success(try UsageStoreTests().snapshot())); await store.waitForRefresh()
        bar.activate(.host(1))
        let next = store.nextRefreshAt
        let value = MenuAppearance(defaults: try defaults())
        value.setSymbol(.gauge)
        value.setIconSize(18); value.setTextSize(16); value.setIconColor(MenuColor(red: 1, green: 0, blue: 0)); value.reset()
        let panel = UsagePresentationController(store: store, settings: {})
        panel.presentation.details = true; panel.resizeIfNeeded()
        let strip = TouchBarUsageHost(store: store); strip.frame.size = NSSize(width: 180, height: 30)
        strip.layoutSubtreeIfNeeded(); strip.nextPage()
        store.language = .de
        await Task.yield()
        XCTAssertEqual(store.nextRefreshAt, next)
        XCTAssertEqual(presenter.presents, 1)
        let calls = await gate.calls; XCTAssertEqual(calls, 1)
    }
}
