import XCTest
import SwiftUI
import CodexCore
@testable import CodexUsage

@MainActor final class ExtensionRenderTests: XCTestCase {
    func testAllLanguagesBothAppearancesAndInvalidation() async throws {
        let gate = FetchGate(); let clock = UsageStoreTests.Clock()
        let store = try isolatedUsageStore(gate, testCase: self, now: { clock.date })
        let presenter = FakeTouchBarPresenter()
        let controller = UsageTouchBarController(store: store, presenter: presenter, observeWorkspace: false)
        let suite = "CodexUsage.SettingsRenderTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let appearance = MenuAppearance(defaults: defaults)
        let appAppearance = AppAppearancePreferences(defaults: defaults)
        let login = LoginItemController(service: FakeLoginService())
        defer { controller.shutdown(); store.shutdown() }
        store.refresh(); await gate.waitForStart()
        let value = try UsageStoreTests().snapshot(plan: "A future plan with long metadata", fetchedAt: clock.date,
            usageJSON: #"{"rateLimits":{"primary":{"usedPercent":17,"windowDurationMins":300,"resetsAt":1800000000},"secondary":{"usedPercent":42,"windowDurationMins":10080,"resetsAt":1800500000},"credits":{"hasCredits":true,"balance":"sample 12.34"}},"rateLimitResetCredits":{"availableCount":3}}"#)
        await gate.finish(.success(value)); await store.waitForRefresh()
        for language in AppLanguage.allCases.filter({ $0 != .system }) {
            store.language = language
            for scheme in [ColorScheme.light, .dark] {
                let suffix = "\(language.rawValue)-\(scheme)"
                try render(UsageView(store: store, settings: {}), name: "popover-" + suffix, scheme: scheme, width: 360)
                try render(SettingsView(store: store, appearance: appearance, appAppearance: appAppearance,
                                        touchBar: controller, login: login).frame(width: 600, height: 620),
                           name: "settings-" + suffix, scheme: scheme, width: 600)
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
        clock.date.addTimeInterval(331)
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
        XCTAssertTrue(accessible.contains("Critical remaining"), accessible)
    }

    private func render<V: View>(_ view: V, name: String, scheme: ColorScheme, width: CGFloat) throws {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, scheme)
            .background(scheme == .dark ? Color.black : Color.white))
        host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        host.frame.size = host.fittingSize
        let window = NSWindow(contentRect: host.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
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
