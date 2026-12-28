import XCTest
import AppKit
import SwiftUI
import Combine
import IconSwitching
@testable import CodexUsage

@MainActor final class ModernSettingsTests: XCTestCase {
    private func defaults() throws -> (UserDefaults, String) {
        let name = "CodexUsage.ModernSettingsTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return (defaults, name)
    }

    func testAppearanceDefaultsDoNotWriteOrRewriteUnknownPreferences() throws {
        let (defaults, name) = try defaults()
        XCTAssertEqual(AppAppearancePreferences(defaults: defaults).choice, .system)
        XCTAssertNil(defaults.object(forKey: AppAppearancePreferences.key))
        for unknown in ["future-appearance" as Any, 7, true] {
            defaults.set(unknown, forKey: AppAppearancePreferences.key)
            defaults.set("untouched", forKey: "unrelatedPreference")
            let before = defaults.persistentDomain(forName: name) as NSDictionary?
            XCTAssertEqual(AppAppearancePreferences(defaults: defaults).choice, .system)
            XCTAssertEqual(defaults.persistentDomain(forName: name) as NSDictionary?, before)
        }
    }

    func testAppearancePersistenceAndOwnedWindowPopoverOverridesReturnToInheritance() throws {
        let (defaults, name) = try defaults()
        let preferences = AppAppearancePreferences(defaults: defaults)
        let application = NSApplication.shared
        let applicationAppearance = application.appearance
        let globalAppearance = defaults.object(forKey: "AppleInterfaceStyle") as? String
        let existing = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                                styleMask: .borderless, backing: .buffered, defer: false)
        let popover = NSPopover()
        for choice in [AppAppearance.light, .dark, .system] {
            preferences.select(choice)
            preferences.apply(to: existing)
            preferences.apply(to: popover)
            let newlyOwned = NSWindow(contentRect: existing.frame, styleMask: .borderless,
                                      backing: .buffered, defer: false)
            preferences.apply(to: newlyOwned)
            XCTAssertEqual(existing.appearance?.name, choice.native?.name)
            XCTAssertEqual(popover.appearance?.name, choice.native?.name)
            XCTAssertEqual(newlyOwned.appearance?.name, choice.native?.name)
            XCTAssertEqual(AppAppearancePreferences(defaults: defaults).choice, choice)
            XCTAssertEqual(defaults.string(forKey: AppAppearancePreferences.key), choice.rawValue)
            XCTAssertTrue(application.appearance === applicationAppearance)
            // Suite reads inherit the global style; its presence is not a local write.
            XCTAssertNil(defaults.persistentDomain(forName: name)?["AppleInterfaceStyle"])
            XCTAssertEqual(defaults.object(forKey: "AppleInterfaceStyle") as? String, globalAppearance)
        }
        XCTAssertNil(existing.appearance)
        XCTAssertNil(popover.appearance)
    }

    func testColorPanelPreparationDoesNotDisplayItAndSystemClearsItsOverride() throws {
        let (defaults, name) = try defaults()
        let preferences = AppAppearancePreferences(defaults: defaults)
        let applicationAppearance = NSApplication.shared.appearance
        let existed = NSColorPanel.sharedColorPanelExists
        let originalAppearance = existed ? NSColorPanel.shared.appearance : nil
        let originallyVisible = existed ? NSColorPanel.shared.isVisible : false
        preferences.applyToSharedColorPanel()
        if !existed { XCTAssertFalse(NSColorPanel.sharedColorPanelExists) }
        preferences.select(.light)
        preferences.applyToSharedColorPanel()
        XCTAssertTrue(NSColorPanel.sharedColorPanelExists)
        let panel = NSColorPanel.shared
        defer { panel.appearance = originalAppearance }
        for choice in [AppAppearance.light, .dark, .system] {
            preferences.select(choice)
            preferences.applyToSharedColorPanel()
            XCTAssertEqual(panel.appearance?.name, choice.native?.name)
            XCTAssertEqual(panel.isVisible, originallyVisible)
            XCTAssertTrue(NSApplication.shared.appearance === applicationAppearance)
            XCTAssertNil(defaults.persistentDomain(forName: name)?["AppleInterfaceStyle"])
        }
        XCTAssertNil(panel.appearance)
    }

    func testPresentationChangesPreservePublishedUsageDeadlinesAndConsumedTouchBarSession() async throws {
        let (defaults, _) = try defaults()
        defaults.set(15, forKey: "refreshMinutes")
        let clock = UsageStoreTests.Clock()
        let gate = FetchGate()
        let store = UsageStore(defaults: defaults, schedulingEnabled: false,
                               now: { clock.date }, instant: { clock.instant }, fetch: { try await gate.fetch() })
        let preferences = AppAppearancePreferences(defaults: defaults)
        let menu = MenuAppearance(defaults: defaults)
        menu.setIconColor(MenuColor(red: 0.8, green: 0.1, blue: 0.2))
        menu.setTextColor(MenuColor(red: 0.2, green: 0.5, blue: 0.9))
        menu.setSymbol(.hourglass)
        let iconService = ApplicationIconControllerTests.Service()
        let icons = ApplicationIconController(service: iconService, onReady: { XCTFail("Presentation must not restart") })
        icons.selected = .lightFrosted
        store.touchBarEnabled = true
        let presenter = FakeTouchBarPresenter()
        let touchBar = UsageTouchBarController(store: store, presenter: presenter, workspace: nil)
        let loginService = FakeLoginService(); loginService.status = .enabled
        let login = LoginItemController(service: loginService)
        defer { touchBar.shutdown(); store.shutdown() }
        touchBar.activate(.host(17))
        touchBar.activate(.utility)
        XCTAssertEqual(touchBar.session.consumedHost, 17)
        store.refresh()
        await gate.waitForStart()
        await gate.finish(.success(try UsageStoreTests().snapshot(clock: clock)))
        await store.waitForRefresh()
        let deadline = store.nextRefreshAt
        let measured = store.lastUsageAt
        let verified = store.lastVerifiedAt
        let remaining = store.visibleSnapshot?.usage.main?.primary?.remaining
        let menuIcon = menu.iconColor
        let menuText = menu.textColor
        let consumed = touchBar.session.consumedHost
        let presents = presenter.presents
        let dismisses = presenter.dismisses
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let popover = NSPopover()
        for choice in AppAppearance.allCases {
            preferences.select(choice)
            preferences.apply(to: window)
            preferences.apply(to: popover)
            for language in AppLanguage.allCases {
                store.language = language
                store.refreshPresentationLocale()
                touchBar.updateSettingsAndControls()
                await Task.yield()
                XCTAssertEqual(store.nextRefreshAt, deadline)
                XCTAssertEqual(store.nextRefreshDelay, 900)
                XCTAssertEqual(store.lastUsageAt, measured)
                XCTAssertEqual(store.lastVerifiedAt, verified)
                XCTAssertEqual(store.visibleSnapshot?.usage.main?.primary?.remaining, remaining)
                XCTAssertFalse(store.stale)
                XCTAssertFalse(store.refreshing)
                XCTAssertNil(store.error)
                XCTAssertEqual(store.interval, 15)
                XCTAssertEqual(touchBar.session.consumedHost, consumed)
                XCTAssertFalse(touchBar.session.requested)
                XCTAssertEqual(presenter.presents, presents)
                XCTAssertEqual(presenter.dismisses, dismisses)
                XCTAssertEqual(menu.iconColor, menuIcon)
                XCTAssertEqual(menu.textColor, menuText)
                XCTAssertEqual(menu.symbol, .hourglass)
                XCTAssertEqual(icons.selected, .lightFrosted)
                XCTAssertEqual(icons.current, .midnight)
                XCTAssertFalse(icons.applying)
                XCTAssertFalse(icons.readyToRestart)
                XCTAssertTrue(icons.canApply)
                XCTAssertTrue(iconService.calls.isEmpty)
                XCTAssertEqual(preferences.choice, choice)
                XCTAssertTrue(login.requested)
                XCTAssertEqual(login.status, .enabled)
                XCTAssertEqual(loginService.registrations + loginService.unregistrations, 0)
            }
        }
        let count = await gate.calls
        XCTAssertEqual(count, 1)
        // Returning to the same host must preserve its consumed presentation.
        touchBar.activate(.host(17))
        XCTAssertEqual(presenter.presents, presents)
    }

    func testIconTogglePreservesChoicesAndLeavesPercentageSizeAdjustable() throws {
        let (defaults, name) = try defaults()
        let store = UsageStore(defaults: defaults, schedulingEnabled: false, fetch: {
            XCTFail("Icon settings must not fetch"); throw CancellationError()
        })
        defer { store.shutdown() }
        let menu = MenuAppearance(defaults: defaults)
        menu.setIconSize(15)
        menu.setIconColor(MenuColor(red: 0.1, green: 0.2, blue: 0.8))
        menu.setSymbol(.gauge)
        let original = defaults.persistentDomain(forName: name)
        let view = SettingsView(store: store, appearance: menu, appAppearance: AppAppearancePreferences(defaults: defaults),
                                login: LoginItemController(service: FakeLoginService()))
        let window = SettingsWindow.make(title: "Fixture", view: view, available: NSSize(width: 1440, height: 900))
        defer { window.close() }
        let host = try XCTUnwrap(window.contentView)
        func sizes() throws -> [NSStepper] {
            settle(host)
            let controls = descendants(host).compactMap { $0 as? NSStepper }
                .sorted { $0.convert($0.bounds, to: host).minY < $1.convert($1.bounds, to: host).minY }
            return try XCTUnwrap(controls.count == 2 ? controls : nil, "Expected both native size steppers")
        }
        let enabled = try sizes()
        XCTAssertTrue(enabled.allSatisfy(\.isEnabled))
        store.showIcon = false
        let hidden = try sizes()
        XCTAssertFalse(hidden[0].isEnabled)
        XCTAssertTrue(hidden[1].isEnabled)
        let percentage = hidden[1]
        percentage.doubleValue += percentage.increment
        XCTAssertTrue(percentage.sendAction(percentage.action, to: percentage.target))
        XCTAssertEqual(menu.textSize, 13)
        store.showIcon = true
        let restored = try sizes()
        XCTAssertTrue(restored.allSatisfy(\.isEnabled))
        for key in ["menuIconSize", "menuIconColor", "menuSymbol"] {
            XCTAssertNotNil(original?[key])
            XCTAssertEqual(defaults.object(forKey: key) as? NSObject, original?[key] as? NSObject)
        }
        let icon = restored[0]
        icon.doubleValue -= icon.increment
        XCTAssertTrue(icon.sendAction(icon.action, to: icon.target))
        XCTAssertEqual(menu.iconSize, 14)
        XCTAssertFalse(store.refreshing)
    }

    func testMenuResetRemainsScopedWhenAppAppearanceAndLanguageArePresent() throws {
        let (defaults, _) = try defaults()
        defaults.set("ru", forKey: "appLanguage")
        defaults.set(15, forKey: "refreshMinutes")
        defaults.set(false, forKey: "showIcon")
        let preferences = AppAppearancePreferences(defaults: defaults)
        preferences.select(.dark)
        let menu = MenuAppearance(defaults: defaults)
        menu.setIconSize(18)
        menu.setTextSize(16)
        menu.setSymbol(.chart)
        menu.setIconColor(MenuColor(red: 1, green: 0, blue: 0))
        menu.setTextColor(MenuColor(red: 0, green: 0, blue: 1))
        menu.reset()
        XCTAssertEqual(menu.iconSize, 12)
        XCTAssertEqual(menu.textSize, 12)
        XCTAssertEqual(menu.symbol, .diamond)
        XCTAssertNil(menu.iconColor)
        XCTAssertNil(menu.textColor)
        XCTAssertEqual(preferences.choice, .dark)
        XCTAssertEqual(defaults.string(forKey: AppAppearancePreferences.key), "dark")
        XCTAssertEqual(defaults.string(forKey: "appLanguage"), "ru")
        XCTAssertEqual(defaults.integer(forKey: "refreshMinutes"), 15)
        XCTAssertFalse(defaults.bool(forKey: "showIcon"))
    }

    func testSettingsWindowViewportIsScreenCappedAndOnlyVerticallyResizable() throws {
        for available in [NSSize(width: 1440, height: 900), NSSize(width: 640, height: 600),
                          NSSize(width: 800, height: 480)] {
            let window = SettingsWindow.make(title: "Fixture", view: Text("Fixture"), available: available)
            let content = try XCTUnwrap(window.contentView)
            let expectedWidth = min(600, available.width - 80)
            let expectedHeight = min(620, available.height - 80)
            XCTAssertEqual(content.bounds.width, expectedWidth, accuracy: 0.5)
            XCTAssertEqual(content.bounds.height, expectedHeight, accuracy: 0.5)
            XCTAssertEqual(window.contentMinSize.width, expectedWidth)
            XCTAssertEqual(window.contentMaxSize.width, expectedWidth)
            XCTAssertLessThanOrEqual(window.contentMinSize.height, expectedHeight)
            XCTAssertEqual(window.contentMaxSize.height, available.height - 80)
            XCTAssertTrue(window.styleMask.contains(.resizable))
            window.setContentSize(NSSize(width: expectedWidth, height: window.contentMinSize.height))
            content.layoutSubtreeIfNeeded()
            XCTAssertEqual(content.bounds.height, window.contentMinSize.height, accuracy: 0.5)
        }
    }

    func testNativeSettingsFixturesUseInjectedServicesAcrossLanguagesAndAppearances() throws {
        let (defaults, _) = try defaults()
        let store = UsageStore(defaults: defaults, schedulingEnabled: false, fetch: { throw CancellationError() })
        defer { store.shutdown() }
        let menu = MenuAppearance(defaults: defaults)
        let preferences = AppAppearancePreferences(defaults: defaults)
        let loginService = FakeLoginService()
        loginService.status = .notFound
        loginService.fails = true
        let login = LoginItemController(service: loginService)
        login.setEnabled(true) // Only the injected fake receives this call.
        XCTAssertNotNil(login.error)
        let iconService = ApplicationIconControllerTests.Service()
        let icons = ApplicationIconController(service: iconService, onReady: { XCTFail("Rendering must not restart") })
        icons.selected = .lightFrosted
        let variants: [(String, UsageAccessibility)] = [
            ("", UsageAccessibility()),
            ("-accessibility-fallback", UsageAccessibility(reduceTransparency: true,
                                                          increaseContrast: true, reduceMotion: true))
        ]
        for language in AppLanguage.allCases.filter({ $0 != .system }) {
            store.language = language
            for choice in AppAppearance.allCases {
                preferences.select(choice)
                for (suffix, accessibility) in variants {
                    let view = SettingsView(store: store, appearance: menu, appAppearance: preferences,
                                            applicationIcon: icons, login: login, iconPreview: preview)
                        .environment(\.usageAccessibility, accessibility)
                    let window = SettingsWindow.make(title: store.text("QuotaTile Settings"), view: view,
                                                     available: NSSize(width: 1440, height: 900))
                    preferences.apply(to: window)
                    let content = try XCTUnwrap(window.contentView)
                    settle(content)
                    XCTAssertEqual(content.bounds.size, NSSize(width: 600, height: 620))
                    let context = "\(language.rawValue)-\(choice.rawValue)\(suffix)"
                    try capture(content, name: "modern-settings-\(context)-top")
                    let scrolls = descendants(content).compactMap { $0 as? NSScrollView }.filter { $0.hasVerticalScroller }
                    if let scroll = scrolls.first, let document = scroll.documentView {
                        XCTAssertEqual(scrolls.count, 1, "General Settings must have one native vertical scrolling owner: \(context)")
                        XCTAssertLessThanOrEqual(document.bounds.width, scroll.contentSize.width + 1, context)
                        XCTAssertGreaterThan(document.bounds.height, scroll.contentSize.height,
                                             "Long login/error copy must scroll instead of expanding the viewport: \(context)")
                        let bottom = document.isFlipped ? max(0, document.bounds.height - scroll.contentSize.height) : 0
                        scroll.contentView.scroll(to: NSPoint(x: 0, y: bottom))
                        scroll.reflectScrolledClipView(scroll.contentView)
                        settle(content)
                        try capture(content, name: "modern-settings-\(context)-bottom")
                    } else {
                        print("NATIVE SETTINGS SCROLL INSPECTION UNAVAILABLE: \(context); bitmap fixture only")
                    }
                }
            }
        }
        XCTAssertEqual(loginService.registrations, 1)
        XCTAssertEqual(loginService.unregistrations, 0)
        XCTAssertTrue(iconService.calls.isEmpty)
        XCTAssertEqual(icons.selected, .lightFrosted)
        XCTAssertFalse(store.refreshing)
    }

    func testSettingsControlsFitNarrowViewportWithCustomColorsAndLongStatus() throws {
        let (defaults, _) = try defaults()
        let store = UsageStore(defaults: defaults, schedulingEnabled: false, fetch: { throw CancellationError() })
        defer { store.shutdown() }
        let menu = MenuAppearance(defaults: defaults)
        menu.setIconSize(18); menu.setTextSize(16)
        menu.setIconColor(MenuColor(red: 0.1, green: 0.4, blue: 0.8))
        menu.setTextColor(MenuColor(red: 0.8, green: 0.1, blue: 0.2))
        let preferences = AppAppearancePreferences(defaults: defaults)
        let service = FakeLoginService(); service.status = .requiresApproval
        let login = LoginItemController(service: service)
        let icons = ApplicationIconController(service: ApplicationIconControllerTests.Service(), onReady: {})
        for language in AppLanguage.allCases.filter({ $0 != .system }) {
            store.language = language
            for choice in [AppAppearance.light, .dark] {
                preferences.select(choice)
                let view = SettingsView(store: store, appearance: menu, appAppearance: preferences,
                                        applicationIcon: icons, login: login, iconPreview: preview)
                    .environment(\.usageAccessibility, UsageAccessibility(reduceTransparency: true,
                                                                         increaseContrast: true, reduceMotion: true))
                let window = SettingsWindow.make(title: "Fixture", view: view, available: NSSize(width: 640, height: 500))
                preferences.apply(to: window)
                let content = try XCTUnwrap(window.contentView); settle(content)
                XCTAssertEqual(content.bounds.size, NSSize(width: 560, height: 420))
                let scrolls = descendants(content).compactMap { $0 as? NSScrollView }.filter { $0.hasVerticalScroller }
                XCTAssertEqual(scrolls.count, 1)
                let scroll = try XCTUnwrap(scrolls.first)
                let document = try XCTUnwrap(scroll.documentView)
                XCTAssertLessThanOrEqual(document.bounds.width, scroll.contentSize.width + 1)
                for (name, fraction) in [("top", 0.0), ("middle", 0.5), ("bottom", 1.0)] {
                    let travel = max(0, document.bounds.height - scroll.contentSize.height)
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: document.isFlipped ? travel * fraction : travel * (1 - fraction)))
                    scroll.reflectScrolledClipView(scroll.contentView); settle(content)
                    try capture(content, name: "modern-settings-narrow-\(language.rawValue)-\(choice.rawValue)-\(name)")
                }
            }
        }
        XCTAssertEqual(service.registrations + service.unregistrations, 0)
        XCTAssertFalse(store.refreshing)
    }

    func testGeneralSettingsResizingPreservesScrollingAndPreferences() throws {
        let (defaults, name) = try defaults()
        defaults.set("fr", forKey: "appLanguage")
        defaults.set(15, forKey: "refreshMinutes")
        let store = UsageStore(defaults: defaults, schedulingEnabled: false, fetch: {
            XCTFail("Resizing Settings must not fetch usage")
            throw CancellationError()
        })
        defer { store.shutdown() }
        let menu = MenuAppearance(defaults: defaults)
        let preferences = AppAppearancePreferences(defaults: defaults)
        let loginService = FakeLoginService(); loginService.status = .enabled
        let login = LoginItemController(service: loginService)
        let iconService = ApplicationIconControllerTests.Service()
        let icons = ApplicationIconController(service: iconService, onReady: {
            XCTFail("Resizing Settings must not restart")
        })
        for choice in [AppAppearance.light, .dark] {
            preferences.select(choice)
            let before = defaults.persistentDomain(forName: name) as NSDictionary?
            let view = SettingsView(store: store, appearance: menu, appAppearance: preferences,
                                    applicationIcon: icons, login: login, iconPreview: preview)
            let window = SettingsWindow.make(title: "Fixture", view: view,
                                             available: NSSize(width: 1440, height: 900))
            preferences.apply(to: window)
            let content = try XCTUnwrap(window.contentView)
            for height in [420.0, 620, 820, 420] {
                window.setContentSize(NSSize(width: 600, height: height))
                settle(content)
                XCTAssertEqual(content.bounds.size, NSSize(width: 600, height: height))
                let scrolls = descendants(content).compactMap { $0 as? NSScrollView }
                    .filter { $0.hasVerticalScroller }
                XCTAssertEqual(scrolls.count, 1)
                let scroll = try XCTUnwrap(scrolls.first)
                let document = try XCTUnwrap(scroll.documentView)
                XCTAssertLessThanOrEqual(document.bounds.width, scroll.contentSize.width + 1)
                let travel = document.bounds.height - scroll.contentSize.height
                XCTAssertGreaterThan(travel, 0)
                for (position, fraction) in [("top", 0.0), ("bottom", 1.0)] {
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: document.isFlipped ? travel * fraction : travel * (1 - fraction)))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    settle(content)
                    XCTAssertEqual(scroll.contentView.bounds.minY,
                                   document.isFlipped ? travel * fraction : travel * (1 - fraction), accuracy: 1)
                    try capture(content, name: "hierarchy-resized-fr-\(choice.rawValue)-\(Int(height))-\(position)")
                }
                XCTAssertEqual(defaults.persistentDomain(forName: name) as NSDictionary?, before)
                XCTAssertEqual(store.interval, 15)
                XCTAssertEqual(store.language, .fr)
                XCTAssertEqual(icons.selected, .midnight)
                XCTAssertFalse(store.refreshing)
            }
        }
        XCTAssertEqual(loginService.registrations + loginService.unregistrations, 0)
        XCTAssertTrue(iconService.calls.isEmpty)
    }

    func testFixedPackageSettingsOmitTheIconGridAndRestartControls() throws {
        let (defaults, _) = try defaults()
        let store = UsageStore(defaults: defaults, schedulingEnabled: false, fetch: {
            XCTFail("Settings must not fetch usage")
            throw CancellationError()
        })
        defer { store.shutdown() }
        let fixed = AppDelegate(packageMode: .fixedIcon, iconLease: nil, store: store)
        let privateApp = AppDelegate(packageMode: .iconSwitching, iconLease: nil, store: store)
        XCTAssertNil(fixed.applicationIcon)
        XCTAssertNotNil(privateApp.applicationIcon)
        var previews = Set<ApplicationIconChoice>()
        func renderedHeight(_ controller: ApplicationIconController?) throws -> CGFloat {
            let view = SettingsView(store: store, appearance: MenuAppearance(defaults: defaults),
                                    appAppearance: AppAppearancePreferences(defaults: defaults),
                                    applicationIcon: controller,
                                    login: LoginItemController(service: FakeLoginService()),
                                    iconPreview: { choice in previews.insert(choice); return nil })
            let window = SettingsWindow.make(title: "Fixture", view: view,
                                             available: NSSize(width: 1440, height: 900))
            let content = try XCTUnwrap(window.contentView)
            settle(content)
            let scroll = try XCTUnwrap(descendants(content).compactMap { $0 as? NSScrollView }
                .first { $0.hasVerticalScroller })
            let document = try XCTUnwrap(scroll.documentView)
            let bottom = max(0, document.bounds.height - scroll.contentSize.height)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: document.isFlipped ? bottom : 0))
            scroll.reflectScrolledClipView(scroll.contentView)
            settle(content)
            return document.bounds.height
        }
        let fixedHeight = try renderedHeight(fixed.applicationIcon)
        XCTAssertTrue(previews.isEmpty)
        let privateHeight = try renderedHeight(privateApp.applicationIcon)
        XCTAssertEqual(previews, Set(ApplicationIconChoice.allCases))
        XCTAssertGreaterThan(privateHeight, fixedHeight + 200)
    }

    func testNativeIconButtonAccessibilityWhenExposedByXCTestHost() throws {
        let service = ApplicationIconControllerTests.Service()
        let icons = ApplicationIconController(service: service, onReady: { XCTFail("Preview selection must not restart") })
        let host = NSHostingView(rootView: ApplicationIconSettingsView(localizer: Localizer(language: .en),
                                                                      controller: icons, preview: preview)
            .frame(width: 518))
        host.frame.size = host.fittingSize
        let window = NSWindow(contentRect: host.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        settle(host)
        let elements = accessibleElements(host)
        let buttons = elements.filter { $0.accessibilityIdentifier()?.hasPrefix("application-icon-") == true }
        guard !buttons.isEmpty else {
            throw XCTSkip("SwiftUI icon accessibility children are not exposed by this XCTest host; keyboard/VoiceOver selection remains a native acceptance limit")
        }
        XCTAssertEqual(buttons.count, 4)
        XCTAssertTrue(buttons.allSatisfy { $0.accessibilityRole() == .button })
        XCTAssertFalse(elements.contains { $0.accessibilityRole() == .radioButton })
        let labels = buttons.compactMap { $0.accessibilityLabel() ?? $0.accessibilityTitle() }
        XCTAssertEqual(Set(labels), Set(ApplicationIconChoice.allCases.map(\.title)))
        XCTAssertEqual(buttons.filter { $0.isAccessibilitySelected() }.count, 1)
        let graphite = try XCTUnwrap(buttons.first { $0.accessibilityIdentifier() == "application-icon-graphite" })
        XCTAssertTrue(graphite.accessibilityPerformPress())
        settle(host)
        XCTAssertEqual(icons.selected, .graphite)
        XCTAssertEqual(icons.current, .midnight)
        XCTAssertTrue(icons.canApply)
        XCTAssertTrue(service.calls.isEmpty)
        withExtendedLifetime(window) {}
    }

    private func preview(_ choice: ApplicationIconChoice) -> NSImage? {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return NSImage(contentsOf: root.appendingPathComponent("Resources/AppIcons/" + choice.resource + ".png"))
    }

    private func descendants(_ view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }

    private func accessibleElements(_ object: Any, depth: Int = 0) -> [any NSAccessibilityProtocol] {
        guard depth < 20, let element = object as? any NSAccessibilityProtocol else { return [] }
        return [element] + (element.accessibilityChildren() ?? []).flatMap { accessibleElements($0, depth: depth + 1) }
    }

    private func settle(_ view: NSView) {
        view.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.03))
        view.layoutSubtreeIfNeeded()
    }

    private func capture(_ view: NSView, name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["CODEX_USAGE_RENDER_REVIEW"] else { return }
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let root = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            .write(to: root.appendingPathComponent(name + ".png"))
    }
}
