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

// Exercise the real notification delivery and removal path on a private center.
// Retain the old callbacks so the test can simulate a delivery already queued.
private final class TestWorkspace: NotificationCenter, @unchecked Sendable {
    @MainActor var foreground = TouchBarSession.Foreground.other
    @MainActor private(set) var handlers = [Notification.Name: @Sendable (Notification) -> Void]()
    @MainActor private(set) var registrations = 0
    @MainActor private var names = [ObjectIdentifier: Notification.Name]()

    override func addObserver(forName name: Notification.Name?, object: Any?, queue: OperationQueue?,
                              using block: @escaping @Sendable (Notification) -> Void) -> NSObjectProtocol {
        let token = super.addObserver(forName: name, object: object, queue: queue, using: block)
        let id = ObjectIdentifier(token)
        MainActor.assumeIsolated {
            guard let name else { return }
            registrations += 1
            names[id] = name
            handlers[name] = block
        }
        return token
    }

    override func removeObserver(_ observer: Any) {
        let id = ObjectIdentifier(observer as AnyObject)
        MainActor.assumeIsolated {
            if let name = names.removeValue(forKey: id) { handlers[name] = nil }
        }
        super.removeObserver(observer)
    }
}

@MainActor final class TouchBarTests: XCTestCase {
    func testObservationLifetimeFollowsBothSwitchesAndDiscardsQueuedEvents() async throws {
        let gate = FetchGate(), store = try isolatedUsageStore(gate, testCase: self)
        let workspace = TestWorkspace(), presenter = FakeTouchBarPresenter()
        workspace.foreground = .host(42)
        var reads = 0
        let deadline = store.nextRefreshAt
        let controller = UsageTouchBarController(store: store, presenter: presenter, workspace: workspace) {
            reads += 1
            return workspace.foreground
        }
        defer { controller.shutdown(); store.shutdown() }
        let resume = NSWorkspace.sessionDidBecomeActiveNotification
        let resign = NSWorkspace.sessionDidResignActiveNotification
        let expected = Set([resume, resign, NSWorkspace.didActivateApplicationNotification,
                            NSWorkspace.didTerminateApplicationNotification])
        XCTAssertEqual(workspace.registrations, 0)
        workspace.post(name: resume, object: nil)
        XCTAssertEqual(reads, 0)
        store.automaticTouchBar = false
        store.touchBarEnabled = true
        XCTAssertTrue(workspace.handlers.isEmpty)
        XCTAssertEqual(reads, 0)
        store.automaticTouchBar = true
        XCTAssertEqual(Set(workspace.handlers.keys), expected)
        XCTAssertEqual(presenter.presents, 1)
        XCTAssertEqual(controller.session.consumedHost, 42)
        let oldResume = try XCTUnwrap(workspace.handlers[resume])
        let oldResign = try XCTUnwrap(workspace.handlers[resign])
        let before = reads
        store.touchBarEnabled = true
        store.language = .vi
        controller.updateSettingsAndControls()
        XCTAssertEqual(workspace.registrations, 4)
        XCTAssertEqual(reads, before)

        store.touchBarEnabled = false
        XCTAssertTrue(workspace.handlers.isEmpty)
        XCTAssertEqual(presenter.dismisses, 1)
        XCTAssertNil(controller.session.consumedHost)
        workspace.foreground = .other
        workspace.post(name: resume, object: nil)
        oldResume(Notification(name: resume))
        XCTAssertEqual(reads, before)
        store.touchBarEnabled = true
        XCTAssertEqual(reads, before + 1)
        XCTAssertEqual(presenter.presents, 1, "The old host is no longer foreground")
        workspace.foreground = .host(51)
        store.automaticTouchBar = false
        XCTAssertTrue(workspace.handlers.isEmpty)
        store.automaticTouchBar = true
        XCTAssertEqual(controller.session.consumedHost, 51)
        XCTAssertEqual(presenter.presents, 2)
        let synced = reads
        oldResume(Notification(name: resume))
        oldResign(Notification(name: resign))
        XCTAssertEqual(reads, synced)
        XCTAssertTrue(controller.session.requested)
        XCTAssertEqual(presenter.dismisses, 1)
        workspace.post(name: resign, object: nil)
        XCTAssertEqual(presenter.dismisses, 2)
        XCTAssertNil(controller.session.consumedHost)
        workspace.post(name: resume, object: nil)
        XCTAssertEqual(presenter.presents, 3)
        controller.visibilityChanged(true)
        controller.visibilityChanged(false)
        workspace.post(name: resume, object: nil)
        XCTAssertEqual(presenter.presents, 3, "User dismissal consumes this foreground session")

        for _ in 0..<3 {
            store.touchBarEnabled = false
            XCTAssertTrue(workspace.handlers.isEmpty)
            store.touchBarEnabled = true
            XCTAssertEqual(Set(workspace.handlers.keys), expected)
        }
        XCTAssertEqual(workspace.registrations, 24)
        XCTAssertEqual(presenter.presents, 6)
        let lastResume = try XCTUnwrap(workspace.handlers[resume])
        let lastReads = reads
        controller.shutdown()
        controller.shutdown()
        XCTAssertTrue(workspace.handlers.isEmpty)
        XCTAssertEqual(presenter.dismisses, 6)
        lastResume(Notification(name: resume))
        store.touchBarEnabled = false
        store.touchBarEnabled = true
        await Task.yield()
        XCTAssertEqual(workspace.registrations, 24)
        XCTAssertEqual(reads, lastReads)
        XCTAssertEqual(store.nextRefreshAt, deadline)
        XCTAssertFalse(store.refreshing)
        let calls = await gate.calls
        XCTAssertEqual(calls, 0)
    }

    func testSavedOptInRequiresReadyAPIAndTheSameHostAtPresentation() throws {
        let name = "CodexUsage.TouchBarOptIn." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: "touchBarEnabled")
        let gate = FetchGate()
        let store = UsageStore(defaults: defaults, schedulingEnabled: false, fetch: { try await gate.fetch() })
        let workspace = TestWorkspace(), presenter = FakeTouchBarPresenter()
        presenter.apiReady = false
        var reads = 0
        let controller = UsageTouchBarController(store: store, presenter: presenter, workspace: workspace) {
            reads += 1
            return .host(reads == 1 ? 17 : 18)
        }
        defer { controller.shutdown(); store.shutdown() }
        XCTAssertEqual(workspace.registrations, 0)
        XCTAssertEqual(reads, 0)
        presenter.apiReady = true
        controller.updateSettingsAndControls()
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(presenter.presents, 0, "A replacement process cannot inherit the attempt")
        workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        XCTAssertEqual(controller.session.consumedHost, 18)
        XCTAssertEqual(presenter.presents, 1)
        controller.handleWorkspaceEvent(NSWorkspace.didTerminateApplicationNotification,
                                        pid: 17, identifier: UsageTouchBarController.hostIdentifier)
        XCTAssertEqual(presenter.dismisses, 0)
        XCTAssertTrue(controller.session.requested)
        let before = reads
        presenter.apiReady = false
        presenter.succeeds = false
        workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        XCTAssertTrue(workspace.handlers.isEmpty)
        XCTAssertNil(controller.session.consumedHost)
        XCTAssertEqual(reads, before)
        XCTAssertEqual(presenter.dismisses, 1)
        XCTAssertTrue(controller.presentationFailed)
        controller.updateSettingsAndControls()
        XCTAssertEqual(presenter.dismisses, 1)
        presenter.succeeds = true
        controller.shutdown()
        XCTAssertEqual(presenter.dismisses, 2)
        XCTAssertFalse(controller.presentationFailed)
        XCTAssertEqual(reads, before)
    }

    func testEnabledLaunchObservesAndDismissesWithoutWaitingForAStoreUpdate() throws {
        let store = try isolatedUsageStore(FetchGate(), testCase: self)
        store.touchBarEnabled = true
        let workspace = TestWorkspace(), presenter = FakeTouchBarPresenter()
        let controller = UsageTouchBarController(store: store, presenter: presenter, workspace: workspace) { .host(12) }
        defer { controller.shutdown(); store.shutdown() }
        XCTAssertEqual(presenter.presents, 1)
        XCTAssertEqual(workspace.handlers.count, 4)
        presenter.succeeds = false
        store.automaticTouchBar = false
        XCTAssertEqual(presenter.dismisses, 1)
        XCTAssertTrue(workspace.handlers.isEmpty)
        XCTAssertNil(controller.session.consumedHost)
        XCTAssertTrue(controller.presentationFailed)
        presenter.succeeds = true
        store.automaticTouchBar = true
        XCTAssertEqual(presenter.dismisses, 2)
        XCTAssertEqual(presenter.presents, 2)
        XCTAssertFalse(controller.presentationFailed)
    }

    func testOptInRespectsBothSavedChoicesWithoutWritingDefaults() throws {
        for enabled: Bool? in [nil, false, true] {
            for automatic: Bool? in [nil, false, true] {
                let name = "CodexUsage.TouchBarDefaults." + UUID().uuidString
                let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
                defer { defaults.removePersistentDomain(forName: name) }
                if let enabled { defaults.set(enabled, forKey: "touchBarEnabled") }
                if let automatic { defaults.set(automatic, forKey: "touchBarWhenCodexActive") }
                let original = defaults.persistentDomain(forName: name) ?? [:]
                let store = UsageStore(defaults: defaults, schedulingEnabled: false, fetch: {
                    XCTFail("Reading the preference must not fetch usage")
                    throw ClientError.timeout
                })
                defer { store.shutdown() }
                XCTAssertEqual(store.touchBarEnabled, enabled ?? false)
                XCTAssertEqual(store.automaticTouchBar, automatic ?? true)
                XCTAssertEqual((defaults.persistentDomain(forName: name) ?? [:]) as NSDictionary, original as NSDictionary)
            }
        }
    }

    func testReleasingAnIdleControllerRemovesItsWorkspaceObservers() throws {
        let store = try isolatedUsageStore(FetchGate(), testCase: self)
        defer { store.shutdown() }
        store.touchBarEnabled = true
        let workspace = TestWorkspace()
        weak var released: UsageTouchBarController?
        do {
            let controller = UsageTouchBarController(
                store: store, presenter: FakeTouchBarPresenter(), workspace: workspace, frontmost: { .other })
            released = controller
            withExtendedLifetime(controller) { XCTAssertEqual(workspace.handlers.count, 4) }
        }
        XCTAssertNil(released)
        XCTAssertTrue(workspace.handlers.isEmpty)
    }

    func testReenablingNeverReplaysThePreviousHost() {
        var state = TouchBarSession()
        _ = state.configure(enabled: true, automatic: true)
        XCTAssertEqual(state.activate(.host(17)), .present)
        XCTAssertEqual(state.configure(enabled: false, automatic: true), .dismiss)
        XCTAssertEqual(state.activate(.host(18)), .none)
        XCTAssertNil(state.consumedHost)
        XCTAssertEqual(state.configure(enabled: true, automatic: true), .none)
        XCTAssertFalse(state.requested)
        XCTAssertEqual(state.activate(.host(18)), .present)
    }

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
        XCTAssertEqual(state.configure(enabled: true, automatic: true), .none)
        XCTAssertEqual(state.activate(.host(7)), .present)
        XCTAssertEqual(state.configure(enabled: true, automatic: false), .dismiss)
        XCTAssertEqual(state.activate(.host(7)), .none)
        XCTAssertFalse(state.requested)
    }
    func testAutomaticOffExplainsInactivityInEachLanguage() throws {
        let store = try isolatedUsageStore(FetchGate(), testCase: self)
        store.touchBarEnabled = true
        let presenter = FakeTouchBarPresenter()
        let controller = UsageTouchBarController(store: store, presenter: presenter, workspace: nil)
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
        XCTAssertEqual(state.configure(enabled: true, automatic: true), .none)
        XCTAssertEqual(state.activate(.host(11)), .present)
        XCTAssertEqual(state.activate(.inactive), .dismiss)
        XCTAssertEqual(state.activate(.host(11)), .present)
    }
    func testAPIUnavailableAndFailedAttemptLeaveMenuUsableWithoutRetryLoop() async throws {
        let gate = FetchGate()
        let store = try isolatedUsageStore(gate, testCase: self)
        store.touchBarEnabled = true
        let presenter = FakeTouchBarPresenter()
        presenter.apiReady = false
        let controller = UsageTouchBarController(store: store, presenter: presenter, workspace: nil)
        defer { controller.shutdown(); store.shutdown() }
        controller.activate(.host(1))
        XCTAssertEqual(presenter.presents, 0)
        XCTAssertFalse(controller.apiReady)
        presenter.apiReady = true
        presenter.succeeds = false
        controller.updateSettingsAndControls()
        XCTAssertEqual(presenter.presents, 0)
        controller.activate(.host(1))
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
        store.touchBarEnabled = true
        let presenter = FakeTouchBarPresenter()
        let controller = UsageTouchBarController(store: store, presenter: presenter, workspace: nil)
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
        store.touchBarEnabled = true
        let presenter = FakeTouchBarPresenter()
        let controller = UsageTouchBarController(store: store, presenter: presenter, workspace: nil)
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
            store.touchBarEnabled = true
            let presenter = FakeTouchBarPresenter()
            let controller = UsageTouchBarController(store: store, presenter: presenter, workspace: nil)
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
        store.touchBarEnabled = true
        let presenter = FakeTouchBarPresenter()
        let controller = UsageTouchBarController(store: store, presenter: presenter, workspace: nil)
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
        store.touchBarEnabled = true
        let presenter = FakeTouchBarPresenter()
        let controller = UsageTouchBarController(store: store, presenter: presenter, workspace: nil)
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
