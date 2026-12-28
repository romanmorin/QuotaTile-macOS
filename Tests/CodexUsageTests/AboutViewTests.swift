import XCTest
import AppKit
import SwiftUI
@testable import CodexCore
@testable import CodexUsage

@MainActor final class AboutViewTests: XCTestCase {
    // Exercise the real SwiftUI action without relying on AppKit button titles or the general pasteboard.
    private final class Driver {
        var press: (() -> Void)?
        var width: CGFloat = 0
    }
    private struct TestStyle: PrimitiveButtonStyle {
        let driver: Driver
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.fixedSize()
                .onAppear { driver.press = { configuration.trigger() } }
                .background {
                    GeometryReader { proxy in
                        Color.clear.onChange(of: proxy.size.width, initial: true) { _, width in
                            driver.width = width
                        }
                    }
                }
        }
    }

    func testDiagnosticsCopyConfirmationRepeatsClearsOnFailureAndDoesNotSurviveClosing() async throws {
        let gate = FetchGate(), store = try isolatedUsageStore(gate, testCase: self)
        defer { store.shutdown() }
        store.language = .en
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let driver = Driver()
        let deadline = store.nextRefreshAt
        var failCopy = false
        let view = DiagnosticsCopyButton(store: store) {
            !failCopy && store.copySupportDiagnostics(to: board)
        }.buttonStyle(TestStyle(driver: driver))
        let window = SettingsWindow.make(title: "Fixture", view: view, available: NSSize(width: 1440, height: 900))
        let host = try XCTUnwrap(window.contentView)
        window.orderFront(nil)
        defer { driver.press = nil; window.close() }
        func press() async throws {
            try XCTUnwrap(driver.press)()
            try await Task.sleep(for: .milliseconds(90))
        }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(90))
        let idle = driver.width
        try await press()
        let copied = driver.width
        XCTAssertGreaterThan(copied, 0)
        XCTAssertLessThan(copied, idle)
        XCTAssertEqual(board.string(forType: .string), store.supportDiagnostics)
        try await Task.sleep(for: .seconds(1))
        try await press()
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(driver.width, copied, "The first timeout must not clear a newer confirmation")
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(driver.width, idle)
        try await press()
        failCopy = true
        try await press()
        XCTAssertEqual(driver.width, idle)
        failCopy = false
        try await press()
        XCTAssertEqual(driver.width, copied)
        let unrelated = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        unrelated.isReleasedWhenClosed = false
        unrelated.close()
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertEqual(driver.width, copied)
        window.close()
        try await Task.sleep(for: .milliseconds(100))
        window.orderFront(nil)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(driver.width, idle)
        let calls = await gate.calls
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(store.nextRefreshAt, deadline)
    }

    func testSupportCopyOmitsAccountContentsAndPathsWithoutFetchingOrRescheduling() async throws {
        let gate = FetchGate(), clock = UsageStoreTests.Clock()
        let store = try isolatedUsageStore(gate, testCase: self, clock: clock)
        defer { store.shutdown() }
        store.language = .en
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for version in ["codex-cli 0.159.2", "codex-cli 0.158.0-alpha.2.1", "secret-version-value"] {
            store.refresh(); await gate.waitForStart()
            let fixture = try UsageStoreTests().snapshot(plan: "private-plan", clock: clock,
                usageJSON: #"{"rateLimits":{"primary":{"usedPercent":17},"credits":{"hasCredits":true,"balance":"private-balance"}},"rateLimitResetCredits":{"availableCount":3}}"#)
            let value = Snapshot(account: fixture.account, usage: fixture.usage, fetchedAt: fixture.fetchedAt, acquiredAt: fixture.acquiredAt,
                                 executable: "/Users/private-person/private-folder/codex", version: version)
            await gate.finish(.success(value)); await store.waitForRefresh()
            let deadline = store.nextRefreshAt, measured = store.lastUsageAt
            let before = await gate.calls
            XCTAssertTrue(store.copySupportDiagnostics(to: board))
            let text = try XCTUnwrap(board.string(forType: .string))
            XCTAssertTrue(text.hasPrefix(AppInfo.display + "\n"))
            for excluded in ["private-plan", "private-balance", "private-person", "/Users/", "chatgpt",
                             "Plan:", "Account kind:", "Buckets:", "Window metadata:", "Executable:",
                             "Reset-credit", "Usage limit reset summary", "Protocol:", "secret-version-value"] {
                XCTAssertFalse(text.contains(excluded), excluded)
            }
            XCTAssertTrue(text.contains("Automatic refresh: interval=5m"))
            XCTAssertTrue(text.contains("accepted/published"))
            XCTAssertTrue(text.contains("Last verified account check:"))
            if version.hasPrefix("codex-cli ") { XCTAssertTrue(text.contains(version)) }
            else { XCTAssertTrue(text.contains("Unavailable / redacted")) }
            XCTAssertEqual(store.nextRefreshAt, deadline)
            XCTAssertEqual(store.lastUsageAt, measured)
            XCTAssertFalse(store.refreshing)
            let after = await gate.calls
            XCTAssertEqual(after, before)
        }
    }

    func testProjectLinksOpenOnlyTheSelectedDocumentOnActivation() async throws {
        let gate = FetchGate()
        let store = try isolatedUsageStore(gate, testCase: self)
        defer { store.shutdown() }
        var requested: [URL] = []
        let links = AboutView(store: store).projectLinks
            .environment(\.layoutDirection, .leftToRight)
            .environment(\.openURL, OpenURLAction { url in
                requested.append(url)
                return .handled
            })
        let host = NSHostingView(rootView: links)
        host.frame.size = host.fittingSize
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let buttons = descendants(host).compactMap { $0 as? NSButton }.sorted { $0.frame.minX < $1.frame.minX }
        XCTAssertTrue(requested.isEmpty)
        XCTAssertEqual(buttons.count, 2)
        for (index, button) in buttons.enumerated() {
            button.performClick(nil)
            XCTAssertEqual(requested.count, index + 1)
        }
        XCTAssertEqual(requested.map(\.absoluteString), [
            "https://github.com/romanmorin/QuotaTile-macOS/blob/main/PRIVACY.md",
            "https://github.com/romanmorin/QuotaTile-macOS/blob/main/SECURITY.md"
        ])
        let calls = await gate.calls
        XCTAssertEqual(calls, 0)
        withExtendedLifetime(window) {}
    }

    func testAboutLocalizedCopyAndNativeLayoutAcrossAllLanguagesAndAppearances() throws {
        _ = NSApplication.shared
        let name = "CodexUsage.AboutTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = UsageStore(defaults: defaults, schedulingEnabled: false, fetch: {
            XCTFail("About must not fetch"); throw CancellationError()
        })
        defer { store.shutdown() }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let icon = try XCTUnwrap(NSImage(contentsOf: root.appendingPathComponent("Resources/AppIcons/TwinHorizonMidnight.png")))
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/Info.plist"))
        let info = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let version = try XCTUnwrap(info["CFBundleShortVersionString"] as? String)
        let build = try XCTUnwrap(info["CFBundleVersion"] as? String)
        for language in AppLanguage.allCases.filter({ $0 != .system }) {
            store.language = language
            for key in ["About", "Privacy", "Security", "Your Codex usage at a glance.", "Copied",
                        "Copy a support summary without account details or personal paths."] {
                XCTAssertNotNil(Localizer.translations[language.rawValue]?[key])
            }
            let about = AboutView(store: store, icon: icon, version: "\(version) (\(build))")
            let links = NSHostingView(rootView: about.projectLinks.fixedSize())
            XCTAssertLessThanOrEqual(links.fittingSize.width, 360 - 64, language.rawValue)
            for (appearance, reduced) in [(NSAppearance.Name.aqua, false), (.darkAqua, false),
                                          (.aqua, true), (.darkAqua, true)] {
                let view = about
                    .environment(\.locale, store.localizer.locale)
                    .environment(\.usageAccessibility, reduced ? UsageAccessibility(reduceTransparency: true) : nil)
                    .environment(\.openURL, OpenURLAction { _ in
                        XCTFail("Displaying About must not open a link")
                        return .handled
                    })
                    .background(Color(nsColor: .windowBackgroundColor))
                let host = NSHostingView(rootView: view)
                host.sizingOptions = []
                host.frame = NSRect(x: 0, y: 0, width: 560, height: 420)
                let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
                window.contentView = host
                window.appearance = NSAppearance(named: appearance)
                host.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.04))
                host.layoutSubtreeIfNeeded()
                let scrolls = descendants(host).compactMap { $0 as? NSScrollView }
                let scroll = try XCTUnwrap(scrolls.first)
                XCTAssertEqual(scrolls.count, 1)
                let document = try XCTUnwrap(scroll.documentView)
                XCTAssertLessThanOrEqual(document.bounds.width, scroll.contentSize.width + 1)
                // Offscreen geometry does not establish spoken VoiceOver output.
                if let path = ProcessInfo.processInfo.environment["CODEX_USAGE_RENDER_REVIEW"] {
                    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let directory = URL(fileURLWithPath: path, isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let suffix = reduced ? "-reduced" : ""
                    try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                        .write(to: directory.appendingPathComponent("about-\(language.rawValue)-\(appearance.rawValue)\(suffix).png"))
                }
                window.setContentSize(NSSize(width: 360, height: 260))
                host.layoutSubtreeIfNeeded()
                XCTAssertEqual(host.bounds.size, NSSize(width: 360, height: 260))
                XCTAssertLessThanOrEqual(document.bounds.width, scroll.contentSize.width + 1)
                XCTAssertGreaterThan(document.bounds.height, scroll.contentSize.height)
                withExtendedLifetime(window) {}
            }
        }
        XCTAssertNil(store.lastVerifiedAt)
        XCTAssertFalse(store.refreshing)
    }

    private func descendants(_ view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }
}
