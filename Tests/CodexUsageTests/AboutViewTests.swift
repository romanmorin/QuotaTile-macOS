import XCTest
import AppKit
import SwiftUI
@testable import CodexCore
@testable import CodexUsage

@MainActor final class AboutViewTests: XCTestCase {
    func testSupportCopyOmitsAccountContentsAndPathsWithoutFetchingOrRescheduling() async throws {
        let gate = FetchGate(), clock = UsageStoreTests.Clock()
        let store = try isolatedUsageStore(gate, testCase: self, now: { clock.date })
        defer { store.shutdown() }
        store.language = .en
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for version in ["codex-cli 0.159.2", "codex-cli 0.158.0-alpha.2.1", "secret-version-value"] {
            store.refresh(); await gate.waitForStart()
            let fixture = try UsageStoreTests().snapshot(plan: "private-plan", fetchedAt: clock.date,
                usageJSON: #"{"rateLimits":{"primary":{"usedPercent":17},"credits":{"hasCredits":true,"balance":"private-balance"}},"rateLimitResetCredits":{"availableCount":3}}"#)
            let value = Snapshot(account: fixture.account, usage: fixture.usage, fetchedAt: fixture.fetchedAt,
                                 executable: "/Users/private-person/private-folder/codex", version: version)
            await gate.finish(.success(value)); await store.waitForRefresh()
            let deadline = store.nextRefreshAt, measured = store.lastUsageAt
            let before = await gate.calls
            XCTAssertTrue(store.copySupportDiagnostics(to: board))
            let text = try XCTUnwrap(board.string(forType: .string))
            for excluded in ["private-plan", "private-balance", "private-person", "/Users/", "chatgpt",
                             "Plan:", "Account kind:", "Buckets:", "Window metadata:", "Executable:",
                             "Reset-credit", "Protocol:", "secret-version-value"] {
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
        for language in AppLanguage.allCases.filter({ $0 != .system }) {
            store.language = language
            for key in ["About", "Your Codex usage at a glance.", "Copied",
                        "Copy a support summary without account details or personal paths."] {
                XCTAssertNotNil(Localizer.translations[language.rawValue]?[key])
            }
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let view = AboutView(store: store, icon: icon, version: "1.5.0 (13)")
                    .environment(\.locale, store.localizer.locale)
                    .background(Color(nsColor: .windowBackgroundColor))
                let host = NSHostingView(rootView: view)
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
                // Offscreen SwiftUI hosts expose no AX children on this SDK.
                // Accessibility roles, names and help are checked separately
                // in an account-free live About preview (docs/VALIDATION.md).
                if let path = ProcessInfo.processInfo.environment["CODEX_USAGE_RENDER_REVIEW"] {
                    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let directory = URL(fileURLWithPath: path, isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                        .write(to: directory.appendingPathComponent("about-\(language.rawValue)-\(appearance.rawValue).png"))
                }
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
