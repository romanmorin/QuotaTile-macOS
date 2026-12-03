import XCTest
import SwiftUI
import CodexCore
@testable import CodexUsage

@MainActor final class UsagePresentationTests: XCTestCase {
    func testActionRowFitsAllSupportedLanguagesWithoutTruncatingLabels() throws {
        let gate = FetchGate()
        let store = try isolatedUsageStore(gate, testCase: self)
        defer { store.shutdown() }
        for language in AppLanguage.allCases.filter({ $0 != .system }) {
            store.language = language
            let natural = NSHostingView(rootView: UsageFooterView(store: store, settings: {}).fixedSize())
            print("ACTION ROW \(language.rawValue) natural width: \(natural.fittingSize.width)")
            XCTAssertLessThanOrEqual(natural.fittingSize.width, 332, "Buttons must fit the preferred 360pt panel at their full native label widths")
            let panel = UsagePresentationController(store: store, settings: {})
            let window = NSWindow(contentViewController: panel)
            window.setContentSize(panel.preferredContentSize)
            panel.view.layoutSubtreeIfNeeded()
            XCTAssertEqual(panel.view.bounds.width, 360)
            XCTAssertLessThan(panel.view.bounds.height, 300)
            // SwiftUI exposes no AX children inside this XCTest host. Verify
            // button labels, order and alignment in the packaged native app.
            try capture(panel.view, name: "actions-\(language.rawValue)")
        }
    }
    func testActualPopoverAndWindowSizingOverflowDisclosureAndStableTicks() async throws {
        let gate = FetchGate(); let clock = UsageStoreTests.Clock()
        let store = try isolatedUsageStore(gate, testCase: self, now: { clock.date })
        defer { store.shutdown() }
        let bar = UsageTouchBarController(store: store, presenter: FakeTouchBarPresenter(), observeWorkspace: false)
        defer { bar.shutdown() }
        let panel = UsagePresentationController(store: store, settings: {})
        let window = NSWindow(contentViewController: panel)
        panel.onSizeChange = { [weak window] in window?.setContentSize($0) }
        panel.configure(available: NSSize(width: 1440, height: 900))
        window.setContentSize(panel.preferredContentSize)
        XCTAssertEqual(panel.view.bounds.width, 360)
        XCTAssertLessThan(panel.view.bounds.height, 300)
        let pop = NSPopover()
        let popContent = UsagePresentationController(store: store, settings: {})
        pop.contentViewController = popContent
        pop.contentSize = popContent.preferredContentSize
        for language in AppLanguage.allCases.filter({ $0 != .system }) {
            store.language = language
            for count in [1, 2, 8] {
                var buckets: [String: Any] = [:]
                for index in 0..<count {
                    buckets[index == 0 ? "codex" : "future-\(index)"] = ["limitName": "Long allowance \(index)", "primary": ["usedPercent": 17, "windowDurationMins": index == 0 ? 300 : 77, "resetsAt": 1_800_000_000]]
                }
                let data = try JSONSerialization.data(withJSONObject: ["rateLimitsByLimitId": buckets])
                let json = try XCTUnwrap(String(data: data, encoding: .utf8))
                store.refresh(); await gate.waitForStart()
                await gate.finish(.success(try UsageStoreTests().snapshot(fetchedAt: clock.date, usageJSON: json))); await store.waitForRefresh()
                panel.resizeIfNeeded(); popContent.resizeIfNeeded()
                window.setContentSize(panel.preferredContentSize)
                pop.contentSize = popContent.preferredContentSize
                panel.view.layoutSubtreeIfNeeded()
                XCTAssertEqual(panel.view.bounds.width, 360)
                XCTAssertLessThanOrEqual(panel.view.bounds.height, 620)
                XCTAssertEqual(panel.preferredContentSize, popContent.preferredContentSize)
                XCTAssertEqual(panel.scrolling, count == 8)
                print("PANEL \(language.rawValue) \(count) buckets: \(panel.preferredContentSize), scrolling \(panel.scrolling)")
                for dark in [false, true] {
                    panel.view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    try capture(panel.view, name: "container-\(language.rawValue)-\(count)-\(dark ? "dark" : "light")")
                }
                let before = panel.resizeCount
                clock.date.addTimeInterval(1); store.updateFreshness(); panel.resizeIfNeeded()
                XCTAssertEqual(panel.resizeCount, before)
                panel.presentation.details = true; panel.resizeIfNeeded()
                XCTAssertGreaterThan(panel.resizeCount, before)
                XCTAssertLessThanOrEqual(panel.preferredContentSize.height, 620)
                panel.presentation.details = false; panel.resizeIfNeeded()
            }
        }
        panel.configure(available: NSSize(width: 350, height: 500))
        XCTAssertEqual(panel.preferredContentSize.width, 318)
        XCTAssertLessThanOrEqual(panel.preferredContentSize.height, 468)
    }
    func testAccessibilityAppearanceVariants() async throws {
        let gate = FetchGate(); let store = try isolatedUsageStore(gate, testCase: self)
        defer { store.shutdown() }
        store.refresh(); await gate.waitForStart()
        await gate.finish(.success(try UsageStoreTests().snapshot())); await store.waitForRefresh()
        for language in AppLanguage.allCases.filter({ $0 != .system }) {
            store.language = language
            for dark in [false, true] {
                let host = NSHostingView(rootView: UsageView(store: store, settings: {})
                    .environment(\.colorScheme, dark ? .dark : .light)
                    .environment(\.usageAccessibility, UsageAccessibility(reduceTransparency: true, increaseContrast: true, reduceMotion: true))
                    .background(dark ? Color.black : Color.white))
                host.frame.size = host.fittingSize
                let window = NSWindow(contentRect: host.bounds, styleMask: .borderless, backing: .buffered, defer: false)
                window.contentView = host
                host.appearance = NSAppearance(named: dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua)
                XCTAssertEqual(host.bounds.width, 360)
                try capture(host, name: "accessibility-\(language.rawValue)-\(dark ? "dark" : "light")")
            }
        }
    }
    private func capture(_ view: NSView, name: String) throws {
        view.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if let path = ProcessInfo.processInfo.environment["CODEX_USAGE_RENDER_REVIEW"] {
            let root = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: root.appendingPathComponent(name + ".png"))
        }
    }
}
