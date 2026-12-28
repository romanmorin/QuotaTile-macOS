import XCTest
import SwiftUI
import CodexCore
@testable import CodexUsage

@MainActor final class ExtensionRenderTests: XCTestCase {
    func testAllLanguagesBothAppearancesAndInvalidation() async throws {
        let gate = FetchGate(); let clock = UsageStoreTests.Clock()
        let store = try isolatedUsageStore(gate, testCase: self, clock: clock)
        let presenter = FakeTouchBarPresenter()
        let controller = UsageTouchBarController(store: store, presenter: presenter, workspace: nil)
        let suite = "CodexUsage.SettingsRenderTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let appearance = MenuAppearance(defaults: defaults)
        let appAppearance = AppAppearancePreferences(defaults: defaults)
        let login = LoginItemController(service: FakeLoginService())
        defer { controller.shutdown(); store.shutdown() }
        store.refresh(); await gate.waitForStart()
        let value = try UsageStoreTests().snapshot(plan: "A future plan with long metadata", clock: clock,
            usageJSON: #"{"rateLimits":{"primary":{"usedPercent":17,"windowDurationMins":300,"resetsAt":1800000000},"secondary":{"usedPercent":42,"windowDurationMins":10080,"resetsAt":1800500000},"credits":{"hasCredits":true,"balance":"sample 12.34"}},"rateLimitResetCredits":{"availableCount":3}}"#)
        await gate.finish(.success(value)); await store.waitForRefresh()
        for language in AppLanguage.allCases.filter({ $0 != .system }) {
            store.language = language
            for scheme in [ColorScheme.light, .dark] {
                let suffix = "\(language.rawValue)-\(scheme)"
                try render(UsageView(store: store, settings: {}), name: "popover-" + suffix, scheme: scheme, width: 360)
                let settings = SettingsView(store: store, appearance: appearance, appAppearance: appAppearance,
                                            touchBar: controller, login: login)
                    .environment(\.colorScheme, scheme)
                // Exercise the tabbed form in its real, window-sized viewport.
                let window = SettingsWindow.make(title: store.text("QuotaTile Settings"), view: settings,
                                                 available: NSSize(width: 1440, height: 900))
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                try capture(window, name: "settings-" + suffix, width: 600)
                let content = try XCTUnwrap(window.contentView)
                XCTAssertEqual(content.bounds.height, 620)
                try checkLanguageSection(in: window, content: content, suffix: suffix)
                XCTAssertEqual(store.language, language)
                try render(TouchBarContentView(store: store).frame(width: 844, height: 30), name: "touchbar-" + suffix, scheme: scheme, width: 844)
            }
        }
        let host = TouchBarUsageHost(store: store)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 844, height: 30), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        host.frame.size = NSSize(width: 844, height: 30)
        host.layoutSubtreeIfNeeded()
        XCTAssertNotNil(store.visibleSnapshot)
        let freshLabels = accessibleText(host)
        XCTAssertTrue(freshLabels.contains("83"), freshLabels)
        // The same mounted view must lose stale accessible values, not merely a new fixture.
        clock.advance(331)
        store.updateFreshness()
        host.layoutSubtreeIfNeeded()
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        let expiredLabels = accessibleText(host)
        XCTAssertFalse(expiredLabels.contains("83"), expiredLabels)
        XCTAssertFalse(expiredLabels.contains("58"), expiredLabels)
        XCTAssertNil(store.visibleSnapshot)
        XCTAssertEqual(store.menuTitle, "—")
        for language in AppLanguage.allCases.filter({ $0 != .system }) {
            store.language = language
            try render(TouchBarContentView(store: store).frame(width: 844, height: 30), name: "touchbar-expired-\(language.rawValue)", scheme: .dark, width: 844)
            XCTAssertFalse(store.statusDescription.contains("83"))
            XCTAssertFalse(store.statusDescription.contains("58"))
        }
        let count = await gate.calls; XCTAssertEqual(count, 1)
    }

    private func checkLanguageSection(in window: NSWindow, content: NSView, suffix: String) throws {
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews.flatMap { [$0] + descendants($0) }
        }
        let scroll = try XCTUnwrap(descendants(content).compactMap { $0 as? NSScrollView }
            .first { $0.hasVerticalScroller })
        let document = try XCTUnwrap(scroll.documentView)
        XCTAssertLessThanOrEqual(document.bounds.width, scroll.contentSize.width + 1, suffix)
        let bottom = document.isFlipped ? max(0, document.bounds.height - scroll.contentSize.height) : 0
        scroll.contentView.scroll(to: NSPoint(x: 0, y: bottom))
        scroll.reflectScrolledClipView(scroll.contentView)
        try capture(window, name: "settings-language-" + suffix, width: 600)
        XCTAssertEqual(scroll.contentView.bounds.minY, bottom, accuracy: 1, suffix)
    }

    func testResetCountsRemeasureAndKeepTheCreditBalanceSeparate() async throws {
        let gate = FetchGate(), clock = UsageStoreTests.Clock()
        clock.date = Date(timeIntervalSince1970: 1_799_991_000)
        let store = try isolatedUsageStore(gate, testCase: self, clock: clock)
        defer { store.shutdown() }
        let panel = UsagePresentationController(store: store, settings: {})
        func publish(_ count: Int?, restricted: Bool = false) async throws {
            let resets = count.map { #","rateLimitResetCredits":{"availableCount":\#($0)}"# } ?? ""
            let value = try UsageStoreTests().snapshot(plan: "plus", clock: clock, usageJSON: #"""
                {"ordinaryUsageAllowed":\#(!restricted),"rateLimits":{
                 "primary":{"usedPercent":25,"windowDurationMins":300,"resetsAt":1800000000},
                 "credits":{"hasCredits":true,"balance":"2468.2500"}}\#(resets)}
                """#)
            store.refresh()
            await gate.waitForStart()
            await gate.finish(.success(value))
            await store.waitForRefresh()
            panel.resizeIfNeeded()
        }

        store.language = .fr
        panel.configure(available: NSSize(width: 350, height: 500))
        try await publish(nil)
        let missing = panel.dataHeight
        try await publish(0)
        let zero = panel.dataHeight
        XCTAssertGreaterThan(zero, missing)
        try await publish(1_234_567_890)
        XCTAssertGreaterThan(panel.dataHeight, zero, "The longer localized count must wrap and resize the panel")
        try await publish(0)
        XCTAssertEqual(panel.dataHeight, zero)
        try await publish(nil)
        XCTAssertEqual(panel.dataHeight, missing)

        for restricted in [false, true] {
            try await publish(restricted ? 0 : 3, restricted: restricted)
            let deadline = store.nextRefreshAt
            let verified = store.lastVerifiedAt
            let requests = await gate.calls
            for language in AppLanguage.allCases where language != .system {
                store.language = language
                panel.resizeIfNeeded()
                let state = restricted ? "restricted" : "normal"
                for scheme in [ColorScheme.light, .dark] {
                    let view = UsageView(store: store, settings: {})
                        .environment(\.usageAccessibility, UsageAccessibility(reduceTransparency: true))
                    try render(view, name: "resets-\(state)-\(language.rawValue)-\(scheme)", scheme: scheme, width: 360)
                }
                XCTAssertFalse(panel.scrolling, language.rawValue)
                XCTAssertEqual(store.nextRefreshAt, deadline)
                XCTAssertEqual(store.lastVerifiedAt, verified)
            }
            let after = await gate.calls
            XCTAssertEqual(after, requests)
        }
    }

    func testRestrictionChangesInMountedPanelAndTouchBar() async throws {
        let gate = FetchGate(), clock = UsageStoreTests.Clock()
        clock.date = Date(timeIntervalSince1970: 1_799_991_000)
        let store = try isolatedUsageStore(gate, testCase: self, clock: clock)
        defer { store.shutdown() }
        let panel = UsagePresentationController(store: store, settings: {})
        let strip = TouchBarUsageHost(store: store)
        func publish(_ json: String) async throws {
            let value = try UsageStoreTests().snapshot(plan: "plus", clock: clock, usageJSON: json)
            store.refresh()
            await gate.waitForStart()
            await gate.finish(.success(value))
            await store.waitForRefresh()
            panel.resizeIfNeeded()
        }
        let window = #""primary":{"usedPercent":25,"windowDurationMins":300,"resetsAt":1800000000}"#
        let credits = #""credits":{"hasCredits":true,"balance":"42"}"#
        for language in AppLanguage.allCases.filter({ $0 != .system }) {
            store.language = language
            var heights: [CGFloat] = []
            for (allowed, cap) in [(true, false), (false, false), (false, true), (true, true), (true, false)] {
                try await publish(#"{"ordinaryUsageAllowed":\#(allowed),"rateLimits":{\#(window),\#(credits),"spendControlReached":\#(cap)}}"#)
                heights.append(panel.dataHeight)
                XCTAssertEqual(panel.preferredContentSize.width, 360)
                XCTAssertFalse(panel.scrolling)
                strip.updateContent()
                let label = try XCTUnwrap(strip.accessibilityLabel())
                XCTAssertEqual(label.contains(store.text("Included usage blocked")), !allowed)
                XCTAssertEqual(label.contains(store.text("Spending limit reached")), cap)
                if language == .de && allowed && heights.count == 1 {
                    try render(UsageView(store: store, settings: {}), name: "unrestricted-de", scheme: .light, width: 360)
                }
                let measured = store.localizer.percent(75)
                let restricted = !allowed || cap
                XCTAssertTrue(label.contains(store.localizer.format(restricted ? "%@ unused" : "%@ remaining", measured)))
                guard restricted else { continue }
                let messages = [allowed ? nil : store.text("Included usage blocked"),
                                cap ? store.text("Spending limit reached") : nil].compactMap { $0 }
                let full = "⚠︎ " + messages.joined(separator: ". ")
                for scheme in [ColorScheme.light, .dark] {
                    strip.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
                    for width: CGFloat in [844, 140, 844] {
                        strip.frame.size = NSSize(width: width, height: 30)
                        strip.layoutSubtreeIfNeeded()
                        let field = try XCTUnwrap(strip.subviews.compactMap { $0 as? NSTextField }.first { !$0.isHidden })
                        XCTAssertTrue(strip.essentialTextFits, language.rawValue)
                        if width == 140 && messages.count == 1 {
                            // A short translation may fit in full without the compact fallback.
                            XCTAssertTrue([full, store.menuTitle].contains(field.stringValue))
                        } else {
                            XCTAssertEqual(field.stringValue, width == 140 ? store.menuTitle : full)
                        }
                        XCTAssertEqual(field.accessibilityLabel(), full)
                    }
                    if !allowed && cap {
                        let suffix = "\(language.rawValue)-\(scheme)"
                        let view = UsageView(store: store, settings: {})
                            .environment(\.usageAccessibility, UsageAccessibility(reduceTransparency: true))
                        try render(view, name: "restricted-" + suffix, scheme: scheme, width: 360)
                        try render(TouchBarContentView(store: store).frame(width: 140, height: 30),
                                   name: "restricted-strip-" + suffix, scheme: scheme, width: 140)
                    }
                }
            }
            XCTAssertLessThan(heights[0], heights[1])
            XCTAssertLessThan(heights[1], heights[2])
            XCTAssertGreaterThan(heights[2], heights[3])
            XCTAssertGreaterThan(heights[3], heights[4])
            XCTAssertEqual(heights[0], heights[4])
        }
    }

    func testSecondaryAndWindowlessSpendingWarnings() async throws {
        let gate = FetchGate(), clock = UsageStoreTests.Clock()
        clock.date = Date(timeIntervalSince1970: 1_799_991_000)
        let store = try isolatedUsageStore(gate, testCase: self, clock: clock)
        defer { store.shutdown() }
        let strip = TouchBarUsageHost(store: store)
        store.language = .en
        let window = #""primary":{"usedPercent":25,"windowDurationMins":300,"resetsAt":1800000000}"#
        let other = #""other":{"limitName":"Additional quota","spendControlReached":true,\#(window),"rateLimitReachedType":"future-private-reason"}"#
        let json = #"{"rateLimitsByLimitId":{"codex":{"limitName":"Codex",\#(window)},\#(other)}}"#
        let secondary = try UsageStoreTests().snapshot(plan: "plus", clock: clock, usageJSON: json)
        store.refresh()
        await gate.waitForStart()
        await gate.finish(.success(secondary))
        await store.waitForRefresh()
        XCTAssertTrue(accessibleText(strip).contains("75% remaining"))
        XCTAssertFalse(accessibleText(strip).contains("Spending limit"))
        XCTAssertFalse((store.diagnostics + store.supportDiagnostics).contains("future-private-reason"))
        XCTAssertFalse(store.localizer.limitStatus("future-private-reason").contains("future-private-reason"))
        XCTAssertTrue(store.localizer.limitStatus("rate_limit_reached").contains("Rate limit reached"))
        try render(UsageView(store: store, settings: {}), name: "restricted-other", scheme: .dark, width: 360)

        let noWindows = try UsageStoreTests().snapshot(plan: "plus", clock: clock,
            usageJSON: #"{"rateLimits":{"spendControlReached":true,"credits":{"hasCredits":true}}}"#)
        store.refresh()
        await gate.waitForStart()
        await gate.finish(.success(noWindows))
        await store.waitForRefresh()
        let credit = try XCTUnwrap(store.visibleSnapshot?.usage.main?.credits)
        XCTAssertEqual(UsageDataView.creditRowText(credit, localizer: store.localizer, restricted: true).detail, "Balance unknown")
        try render(UsageView(store: store, settings: {}), name: "restricted-no-windows", scheme: .light, width: 360)
        XCTAssertTrue(accessibleText(strip).contains("Spending limit reached"))
        store.refresh()
        await gate.waitForStart()
        XCTAssertTrue(accessibleText(strip).contains("previous verified data"))
        await gate.finish(.failure(ClientError.malformed))
        await store.waitForRefresh()
        XCTAssertNil(store.visibleSnapshot)
        XCTAssertFalse(accessibleText(strip).contains("Spending limit reached"))
    }

    func testBoundaryWarningsAcrossBothUsageSurfaces() async throws {
        let gate = FetchGate()
        let store = try isolatedUsageStore(gate, testCase: self)
        defer { store.shutdown() }
        store.refresh(); await gate.waitForStart()
        let snapshot = try UsageStoreTests().snapshot(usageJSON: #"{"rateLimits":{"primary":{"usedPercent":80,"windowDurationMins":300},"secondary":{"usedPercent":90,"windowDurationMins":10080}}}"#)
        await gate.finish(.success(snapshot)); await store.waitForRefresh()
        XCTAssertEqual(store.visibleSnapshot?.usage.main?.primary?.remaining, 20)
        XCTAssertEqual(store.visibleSnapshot?.usage.main?.secondary?.remaining, 10)
        for scheme in [ColorScheme.light, .dark] {
            try render(UsageView(store: store, settings: {}), name: "warnings-popover-\(scheme)", scheme: scheme, width: 360)
            try render(TouchBarContentView(store: store).frame(width: 844, height: 30), name: "warnings-touchbar-\(scheme)", scheme: scheme, width: 844)
        }
        let host = TouchBarUsageHost(store: store)
        host.frame.size = NSSize(width: 844, height: 30)
        host.layoutSubtreeIfNeeded()
        let accessible = accessibleText(host)
        XCTAssertTrue(accessible.contains("Low remaining"), accessible)
        XCTAssertTrue(accessible.contains("Critically low remaining allowance"), accessible)
    }

    private func render<V: View>(_ view: V, name: String, scheme: ColorScheme, width: CGFloat) throws {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, scheme)
            .background(scheme == .dark ? Color.black : Color.white))
        host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        host.frame.size = host.fittingSize
        let window = NSWindow(contentRect: host.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        try capture(window, name: name, width: width)
    }

    private func capture(_ window: NSWindow, name: String, width: CGFloat) throws {
        let host = try XCTUnwrap(window.contentView)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.bounds.width, width, accuracy: 1)
        XCTAssertGreaterThan(host.bounds.height, 20)
        XCTAssertLessThan(host.bounds.height, 1400)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        if let path = ProcessInfo.processInfo.environment["CODEX_USAGE_RENDER_REVIEW"] {
            let root = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: root.appendingPathComponent(name + ".png"))
        }
    }
    private func accessibleText(_ object: Any, depth: Int = 0) -> String {
        guard depth < 15, let element = object as? any NSAccessibilityProtocol else { return "" }
        let own = [element.accessibilityLabel(), element.accessibilityTitle(), element.accessibilityValue() as? String].compactMap { $0 }
        return (own + (element.accessibilityChildren() ?? []).map { accessibleText($0, depth: depth + 1) }).joined(separator: " ")
    }
}
