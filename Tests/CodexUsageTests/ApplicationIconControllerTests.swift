import XCTest
import SwiftUI
import IconSwitching
@testable import CodexUsage

@MainActor final class ApplicationIconControllerTests: XCTestCase {
    final class Service: ApplicationIconService {
        let current: ApplicationIconChoice?
        var available: Bool
        var calls: [ApplicationIconChoice] = []
        var failure: Error?
        var held = false
        var continuation: CheckedContinuation<Void, Error>?
        init(current: ApplicationIconChoice? = .midnight, available: Bool = true) {
            self.current = current; self.available = available
        }
        func prepareAndLaunch(_ choice: ApplicationIconChoice) async throws {
            calls.append(choice)
            if held { try await withCheckedThrowingContinuation { continuation = $0 } }
            if let failure { throw failure }
        }
    }
    func testSelectionAndAppearanceResetDoNotLaunchOrModifyUsagePreferences() throws {
        let name = "CodexUsage.IconControllerTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(15, forKey: "refreshMinutes"); defaults.set("de", forKey: "appLanguage")
        defaults.set(false, forKey: "showIcon"); defaults.set(false, forKey: "touchBarEnabled")
        defaults.set(false, forKey: "touchBarWhenCodexActive")
        let before = defaults.persistentDomain(forName: name) as NSDictionary?
        let service = Service()
        let controller = ApplicationIconController(service: service, onReady: { XCTFail("Selection must not quit") })
        XCTAssertEqual(controller.selected, .midnight)
        XCTAssertFalse(controller.canApply)
        controller.apply()
        controller.selected = .lightFrosted
        XCTAssertTrue(controller.canApply)
        let appearance = MenuAppearance(defaults: defaults)
        appearance.setSymbol(.hourglass); appearance.reset()
        XCTAssertEqual(controller.selected, .lightFrosted)
        XCTAssertTrue(service.calls.isEmpty)
        XCTAssertEqual(defaults.persistentDomain(forName: name) as NSDictionary?, before)
    }
    func testReadyAcknowledgementTriggersExactlyOneNormalQuitAfterPreparation() async throws {
        let service = Service(); service.held = true
        var quits = 0
        let controller = ApplicationIconController(service: service, onReady: { quits += 1 })
        controller.selected = .lightFrosted
        controller.apply(); controller.apply()
        try await waitForStart(service)
        XCTAssertEqual(service.calls, [.lightFrosted]); XCTAssertTrue(controller.applying)
        XCTAssertFalse(controller.canApply); XCTAssertFalse(controller.readyToRestart); XCTAssertEqual(quits, 0)
        service.continuation?.resume(); service.continuation = nil
        await controller.waitForApply()
        XCTAssertTrue(controller.readyToRestart); XCTAssertEqual(quits, 1)
        controller.apply(); XCTAssertEqual(service.calls.count, 1)
        controller.beginShutdown()
        XCTAssertFalse(controller.needsShutdownWait)
    }
    func testFailureKeepsAppUsableAndOnlyPublishesAllowlistedText() async {
        let service = Service(); service.failure = NSError(domain: "private upstream prose", code: 99)
        var quits = 0
        let controller = ApplicationIconController(service: service, onReady: { quits += 1 })
        controller.selected = .lightFrosted; controller.apply(); await controller.waitForApply()
        XCTAssertEqual(quits, 0); XCTAssertFalse(controller.applying); XCTAssertFalse(controller.readyToRestart)
        XCTAssertTrue(controller.canApply)
        XCTAssertEqual(controller.error, "The icon could not be prepared. Your current app has been kept.")
        service.failure = nil; controller.apply(); await controller.waitForApply()
        XCTAssertNil(controller.error); XCTAssertEqual(quits, 1)
    }
    func testNormalQuitDuringPreparationWaitsForCancellationWithoutRestart() async throws {
        let service = Service(); service.held = true
        var quits = 0
        let controller = ApplicationIconController(service: service, onReady: { quits += 1 })
        controller.selected = .lightFrosted; controller.apply()
        try await waitForStart(service)
        controller.beginShutdown()
        XCTAssertTrue(controller.needsShutdownWait); XCTAssertFalse(controller.canApply)
        service.continuation?.resume(throwing: CancellationError()); service.continuation = nil
        await controller.waitForShutdown()
        XCTAssertFalse(controller.needsShutdownWait); XCTAssertFalse(controller.readyToRestart)
        XCTAssertNil(controller.error); XCTAssertEqual(quits, 0)
        controller.apply(); XCTAssertEqual(service.calls.count, 1)
    }
    func testUnknownAndUnavailableInstallationsDoNotStartHelper() {
        for service in [Service(current: nil), Service(available: false)] {
            let controller = ApplicationIconController(service: service, onReady: { XCTFail("Unavailable must not quit") })
            controller.selected = .lightFrosted; controller.apply()
            XCTAssertFalse(controller.canApply); XCTAssertFalse(controller.applying); XCTAssertTrue(service.calls.isEmpty)
        }
        for current in ApplicationIconChoice.allCases {
            let restored = ApplicationIconController(service: Service(current: current), onReady: {})
            XCTAssertEqual(restored.current, current)
            XCTAssertEqual(restored.selected, current)
            for pending in ApplicationIconChoice.allCases {
                restored.selected = pending
                XCTAssertEqual(restored.canApply, pending != current)
                XCTAssertEqual(restored.current, current, "Selecting is not replacement")
            }
            let restarted = ApplicationIconController(service: Service(current: restored.selected), onReady: {})
            XCTAssertEqual(restarted.selected, restarted.current)
            XCTAssertFalse(restarted.canApply)
        }
        let unknown = ApplicationIconController(service: Service(current: nil), onReady: {})
        XCTAssertEqual(unknown.selected, .midnight)
        XCTAssertFalse(unknown.canApply, "A safe preview fallback must not authorize replacing an unknown installation")
    }

    func testArrowNavigationFollowsRowsAndColumnsWithoutWrapping() {
        let choices = ApplicationIconChoice.allCases
        let expected: [[ApplicationIconChoice]] = [
            [.midnight, .lightFrosted, .midnight, .boreal],
            [.midnight, .lightFrosted, .lightFrosted, .graphite],
            [.boreal, .graphite, .midnight, .boreal],
            [.boreal, .graphite, .lightFrosted, .graphite]
        ]
        for (index, choice) in choices.enumerated() {
            for (directionIndex, direction) in [MoveCommandDirection.left, .right, .up, .down].enumerated() {
                XCTAssertEqual(ApplicationIconSettingsView.neighbor(of: choice, direction: direction), expected[index][directionIndex])
            }
        }
    }

    func testLocalizedIconSectionFitsNativeSettingsWidthInBothAppearances() throws {
        let service = Service()
        let controller = ApplicationIconController(service: service, onReady: {})
        controller.selected = .lightFrosted
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for language in AppLanguage.allCases.filter({ $0 != .system }) {
            let localizer = Localizer(language: language)
            for choice in ApplicationIconChoice.allCases {
                XCTAssertEqual(localizer.text(choice.title), choice.title, "Variant names remain proper names in every locale")
            }
            for key in ["Application Icon", "Midnight", "Frost", "Boreal", "Graphite", "Apply and Restart", "Preparing icon…",
                        "Apply restarts QuotaTile and keeps your settings.",
                        "Icon switching is unavailable here. Keep QuotaTile in its original folder.",
                        "The icon could not be prepared. Your current app has been kept."] {
                XCTAssertNotNil(Localizer.translations[language.rawValue]?[key])
            }
            for (scheme, increased) in [(ColorScheme.light, false), (.dark, false), (.light, true), (.dark, true)] {
                let view = ApplicationIconSettingsView(localizer: localizer, controller: controller, preview: {
                    NSImage(contentsOf: root.appendingPathComponent("Resources/AppIcons/" + $0.resource + ".png"))
                }).frame(width: 518).environment(\.colorScheme, scheme)
                    .environment(\.usageAccessibility, UsageAccessibility(reduceTransparency: true, increaseContrast: increased))
                let host = NSHostingView(rootView: view)
                let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
                window.contentView = host
                window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                host.appearance = window.appearance
                host.frame.size = host.fittingSize; host.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
                defer { withExtendedLifetime(window) {} }
                XCTAssertEqual(host.bounds.width, 518, accuracy: 1)
                XCTAssertGreaterThan(host.bounds.height, 300); XCTAssertLessThan(host.bounds.height, 460)
                if let output = ProcessInfo.processInfo.environment["CODEX_USAGE_RENDER_REVIEW"] {
                    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let directory = URL(fileURLWithPath: output, isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to:
                        directory.appendingPathComponent("icon-settings-\(language.rawValue)-\(scheme)-contrast-\(increased).png"))
                }
            }
        }
        XCTAssertTrue(service.calls.isEmpty)
    }
    private func waitForStart(_ service: Service) async throws {
        let deadline = Date().addingTimeInterval(2)
        while service.continuation == nil && Date() < deadline { await Task.yield() }
        XCTAssertNotNil(service.continuation)
    }
}
