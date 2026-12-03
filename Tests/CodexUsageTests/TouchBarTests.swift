import XCTest
import AppKit
import CodexCore
import TouchBarBridge
@testable import CodexUsage

@MainActor final class FakeTouchBarPresenter: TouchBarPresenting {
    var apiReady = true
    var succeeds = true
    var presents = 0
    var dismisses = 0
    func present(_ bar: NSTouchBar) -> Bool { presents += 1; return succeeds }
    func dismiss(_ bar: NSTouchBar) -> Bool { dismisses += 1; return succeeds }
}

@MainActor final class TouchBarTests: XCTestCase {
    func testConsumedSessionSurvivesUtilityFocusAndVisibilityChanges() {
        var state = TouchBarSession()
        XCTAssertEqual(state.configure(enabled: true, automatic: true), .none)
        XCTAssertEqual(state.activate(.host(10)), .present)
        state.presentationEnded()
        XCTAssertEqual(state.activate(.host(10)), .none)
        XCTAssertEqual(state.activate(.utility), .none)
        XCTAssertEqual(state.activate(.host(10)), .none)
        XCTAssertEqual(state.activate(.other), .none)
        XCTAssertEqual(state.activate(.host(10)), .present)
        XCTAssertEqual(state.activate(.utility), .dismiss)
        XCTAssertEqual(state.activate(.host(10)), .none)
    }
    func testAutomaticOffLeavesTouchBarInactiveUntilEnabled() {
        var state = TouchBarSession()
        _ = state.configure(enabled: true, automatic: false)
        _ = state.activate(.utility)
        XCTAssertEqual(state.activate(.host(7)), .none)
        XCTAssertFalse(state.requested)
        XCTAssertEqual(state.configure(enabled: true, automatic: true), .present)
        XCTAssertEqual(state.configure(enabled: true, automatic: false), .dismiss)
        XCTAssertEqual(state.activate(.host(7)), .none)
        XCTAssertFalse(state.requested)
    }
    func testAutomaticOffExplainsInactivityInEachLanguage() throws {
        let store = try isolatedUsageStore(FetchGate(), testCase: self)
        let presenter = FakeTouchBarPresenter()
        let controller = UsageTouchBarController(store: store, presenter: presenter, observeWorkspace: false)
        defer { controller.shutdown(); store.shutdown() }
        store.automaticTouchBar = false
        controller.updateSettingsAndControls()
        controller.activate(.host(7))
        XCTAssertEqual(presenter.presents, 0)
        for language in [AppLanguage.en, .ru, .de] {
            store.language = language
            XCTAssertEqual(controller.statusText, store.text("Automatic Touch Bar display is off. Turn it on to show usage while ChatGPT is foreground."))
        }
    }
    func testRestartInactivityDisableAndReenable() {
        var state = TouchBarSession()
        _ = state.configure(enabled: true, automatic: true)
        _ = state.activate(.host(10))
        XCTAssertEqual(state.terminated(10), .dismiss)
        XCTAssertEqual(state.activate(.host(11)), .present)
        XCTAssertEqual(state.configure(enabled: false, automatic: true), .dismiss)
        XCTAssertEqual(state.activate(.host(11)), .none)
        XCTAssertEqual(state.configure(enabled: true, automatic: true), .present)
        XCTAssertEqual(state.activate(.inactive), .dismiss)
        XCTAssertEqual(state.activate(.host(11)), .present)
    }
    func testAPIUnavailableAndFailedAttemptLeaveMenuUsableWithoutRetryLoop() async throws {
        let gate = FetchGate()
        let store = try isolatedUsageStore(gate, testCase: self)
        let presenter = FakeTouchBarPresenter()
        presenter.apiReady = false
        let controller = UsageTouchBarController(store: store, presenter: presenter, observeWorkspace: false)
        defer { controller.shutdown(); store.shutdown() }
        controller.activate(.host(1))
        XCTAssertEqual(presenter.presents, 0)
        XCTAssertFalse(controller.apiReady)
        presenter.apiReady = true
        presenter.succeeds = false
        controller.updateSettingsAndControls()
        XCTAssertEqual(presenter.presents, 1)
        XCTAssertTrue(controller.presentationFailed)
        controller.activate(.host(1))
        store.language = .de
        controller.updateSettingsAndControls()
        XCTAssertEqual(presenter.presents, 1)
        store.refresh(); await gate.waitForStart()
        await gate.finish(.success(try UsageStoreTests().snapshot()))
        await store.waitForRefresh()
        XCTAssertNotEqual(store.menuTitle, "—")
        XCTAssertEqual(presenter.presents, 1)
    }
    func testAllRefreshEntryPointsCoalesceAndPresentationDoesNotFetch() async throws {
        let gate = FetchGate()
        let store = try isolatedUsageStore(gate, testCase: self)
        let presenter = FakeTouchBarPresenter()
        let controller = UsageTouchBarController(store: store, presenter: presenter, observeWorkspace: false)
        defer { controller.shutdown(); store.shutdown() }
        controller.activate(.host(1))
        controller.visibilityChanged(true)
        controller.visibilityChanged(false)
        store.language = .ru
        controller.updateSettingsAndControls()
        var count = await gate.calls
        XCTAssertEqual(count, 0)
        controller.refreshUsage(); await gate.waitForStart()
        for _ in 0..<30 { store.refresh(); store.refreshIfDue(); controller.refreshUsage() }
        count = await gate.calls
        XCTAssertEqual(count, 1)
        await gate.finish(.success(try UsageStoreTests().snapshot()))
        await store.waitForRefresh()
        XCTAssertEqual(store.visibleSnapshot?.usage.main?.primary?.remaining, 83)
        XCTAssertEqual(presenter.presents, 1)
        controller.shutdown()
        controller.activate(.host(2)); controller.refreshUsage()
        count = await gate.calls
        XCTAssertEqual(count, 1)
        XCTAssertEqual(presenter.dismisses, 1)
    }
    func testActivationEventsPreserveInterveningApplications() async throws {
        let gate = FetchGate()
        let store = try isolatedUsageStore(gate, testCase: self)
        let presenter = FakeTouchBarPresenter()
        let controller = UsageTouchBarController(store: store, presenter: presenter, observeWorkspace: false)
        defer { controller.shutdown(); store.shutdown() }
        let activated = NSWorkspace.didActivateApplicationNotification
        let ownPID = ProcessInfo.processInfo.processIdentifier
        controller.handleWorkspaceEvent(activated, pid: 9, identifier: UsageTouchBarController.hostIdentifier)
        controller.handleWorkspaceEvent(activated, pid: ownPID, identifier: "local.personal.CodexUsage")
        controller.handleWorkspaceEvent(activated, pid: 10, identifier: "test.other")
        controller.handleWorkspaceEvent(activated, pid: 9, identifier: UsageTouchBarController.hostIdentifier)
        XCTAssertEqual(presenter.presents, 2)
        store.automaticTouchBar = false
        controller.updateSettingsAndControls()
        controller.handleWorkspaceEvent(activated, pid: ownPID, identifier: "local.personal.CodexUsage")
        controller.handleWorkspaceEvent(activated, pid: 10, identifier: "test.other")
        controller.handleWorkspaceEvent(activated, pid: 9, identifier: UsageTouchBarController.hostIdentifier)
        XCTAssertFalse(controller.session.requested)
        XCTAssertEqual(presenter.presents, 2)
        let count = await gate.calls; XCTAssertEqual(count, 0)
    }
    func testFailedDismissalRetainsCleanupUntilForegroundDisableOrQuit() throws {
        for cleanup in 0..<3 {
            let store = try isolatedUsageStore(FetchGate(), testCase: self)
            let presenter = FakeTouchBarPresenter()
            let controller = UsageTouchBarController(store: store, presenter: presenter, observeWorkspace: false)
            defer { controller.shutdown(); store.shutdown() }
            controller.activate(.host(1))
            presenter.succeeds = false
            controller.activate(.utility)
            XCTAssertTrue(controller.presentationFailed)
            for _ in 0..<5 { controller.updateSettingsAndControls() }
            XCTAssertEqual(presenter.dismisses, 1) // No data-driven retry loop.
            presenter.succeeds = true
            if cleanup == 0 { controller.activate(.other) }
            else if cleanup == 1 { store.touchBarEnabled = false; controller.updateSettingsAndControls() }
            else { controller.shutdown() }
            XCTAssertEqual(presenter.dismisses, 2)
            XCTAssertEqual(presenter.presents, 1)
            XCTAssertFalse(controller.presentationFailed)
        }
    }
    func testNoPhysicalVisibilityDoesNotRetryOrReadAndInvalidationClearsNativeAccessibility() async throws {
        let gate = FetchGate()
        let store = try isolatedUsageStore(gate, testCase: self)
        let presenter = FakeTouchBarPresenter()
        let controller = UsageTouchBarController(store: store, presenter: presenter, observeWorkspace: false)
        defer { controller.shutdown(); store.shutdown() }
        controller.activate(.host(1))
        // Model a successful call with no physical bar: visibility never becomes true.
        controller.visibilityChanged(false)
        let item = try XCTUnwrap(controller.touchBar(controller.bar, makeItemForIdentifier: .init("usage")) as? NSCustomTouchBarItem)
        let host = try XCTUnwrap(item.view as? TouchBarUsageHost)
        store.refresh(); await gate.waitForStart()
        await gate.finish(.success(try UsageStoreTests().snapshot())); await store.waitForRefresh()
        XCTAssertTrue(host.accessibilityLabel()?.contains("83") == true)
        XCTAssertFalse(host.accessibilityChildren()?.isEmpty ?? true)
        // Native segments and the explicit pager remain available to assistive technology.
        controller.refreshUsage(); await gate.waitForStart()
        await gate.finish(.failure(ClientError.accountChanged)); await store.waitForRefresh()
        XCTAssertFalse(host.accessibilityLabel()?.contains("83") == true)
        XCTAssertNil(store.visibleSnapshot)
        XCTAssertEqual(store.menuTitle, "—")
        for _ in 0..<5 { controller.activate(.host(1)); controller.updateSettingsAndControls() }
        XCTAssertEqual(presenter.presents, 1)
        let count = await gate.calls; XCTAssertEqual(count, 2)
    }
    func testTouchBarExposesRefreshWithoutAppDismissControl() async throws {
        let gate = FetchGate()
        let store = try isolatedUsageStore(gate, testCase: self)
        let presenter = FakeTouchBarPresenter()
        let controller = UsageTouchBarController(store: store, presenter: presenter, observeWorkspace: false)
        defer { controller.shutdown(); store.shutdown() }
        let refreshItem = try XCTUnwrap(controller.touchBar(controller.bar, makeItemForIdentifier: .init("refresh")) as? NSCustomTouchBarItem)
        let button = try XCTUnwrap(refreshItem.view as? NSButton)
        button.performClick(nil)
        await gate.waitForStart()
        XCTAssertTrue(store.refreshing)
        await gate.finish(.failure(ClientError.accountChanged)); await store.waitForRefresh()
        XCTAssertNil(store.visibleSnapshot)
        XCTAssertEqual(store.usageStateLabel, store.text("Account unverified"))
        XCTAssertEqual(controller.bar.defaultItemIdentifiers.map(\.rawValue), ["usage", "refresh"])
        XCTAssertNil(controller.touchBar(controller.bar, makeItemForIdentifier: .init("dismiss")))
        XCTAssertEqual(presenter.dismisses, 0)
    }
}

final class MissingTouchBarMethods: NSObject {}
final class InvalidTouchBarMethods: NSObject {
    @objc(presentSystemModalTouchBar:placement:systemTrayItemIdentifier:)
    class func present(_ bar: NSTouchBar, placement: Int, tray: NSString) -> Bool { false }
    @objc(dismissSystemModalTouchBar:)
    class func dismiss(_ bar: NSTouchBar) {}
}
final class ValidTouchBarMethods: NSObject {
    @objc(presentSystemModalTouchBar:placement:systemTrayItemIdentifier:)
    class func present(_ bar: NSTouchBar, placement: Int, tray: NSString) {}
    @objc(dismissSystemModalTouchBar:)
    class func dismiss(_ bar: NSTouchBar) {}
}
final class TouchBarBridgeTests: XCTestCase {
    func testExactABIValidationWithoutInvokingPrivateAPI() {
        XCTAssertEqual(CUTouchBarValidateClass(MissingTouchBarMethods.self), .unavailable)
        XCTAssertEqual(CUTouchBarValidateClass(InvalidTouchBarMethods.self), .signatureMismatch)
        XCTAssertEqual(CUTouchBarValidateClass(ValidTouchBarMethods.self), .ready)
    }
}
