import XCTest
import AppKit
import Combine
@testable import CodexCore
@testable import CodexUsage

actor FetchGate {
    private var pending: CheckedContinuation<Snapshot, Error>?
    private var started: [CheckedContinuation<Void, Never>] = []
    private(set) var calls = 0
    func fetch(onStart: @Sendable () -> Void = {}) async throws -> Snapshot {
        calls += 1
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            onStart()
            started.forEach { $0.resume() }; started.removeAll()
        }
    }
    func waitForStart() async {
        if pending != nil { return }
        await withCheckedContinuation { started.append($0) }
    }
    func finish(_ result: Result<Snapshot, Error>) { pending?.resume(with: result); pending = nil }
}

@MainActor func isolatedUsageStore(_ gate: FetchGate, testCase: XCTestCase,
                                  now: @escaping @MainActor () -> Date = Date.init) throws -> UsageStore {
    let name = "CodexUsage.ExtensionTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    testCase.addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
    return UsageStore(defaults: defaults, schedulingEnabled: false, now: now, fetch: { try await gate.fetch() })
}

@MainActor final class UsageStoreTests: XCTestCase {
    final class Clock { var date = Date() }
    func snapshot(plan: String = "prolite", used: Int = 17, fetchedAt: Date = Date(), usageJSON: String? = nil) throws -> Snapshot {
        let account = try RPC.decode(AccountResponse.self, data: JSONSerialization.data(withJSONObject: ["account": ["type": "chatgpt", "planType": plan]]))
        let usage = try RPC.decode(UsageResponse.self, data: Data((usageJSON ?? "{\"rateLimits\":{\"primary\":{\"usedPercent\":\(used),\"windowDurationMins\":300}}}").utf8))
        return Snapshot(account: try XCTUnwrap(account.account), usage: usage, fetchedAt: fetchedAt, executable: "/Applications/Codex.app/Contents/Resources/codex", version: "codex-cli 0.test")
    }
    func store(_ gate: FetchGate, now: @escaping @MainActor () -> Date = Date.init) throws -> UsageStore {
        let name = "CodexUsage.Tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return UsageStore(defaults: defaults, schedulingEnabled: false, now: now, fetch: { try await gate.fetch() })
    }
    func testOverlappingRefreshesAndAtomicPublication() async throws {
        let gate = FetchGate(); let store = try store(gate)
        store.refresh(); await gate.waitForStart()
        for _ in 0..<100 { store.refresh() }
        XCTAssertNil(store.snapshot)
        XCTAssertTrue(store.refreshing)
        let calls = await gate.calls; XCTAssertEqual(calls, 1)
        await gate.finish(.success(try snapshot()))
        await store.waitForRefresh()
        XCTAssertEqual(store.snapshot?.plan, "prolite")
        XCTAssertEqual(store.snapshot?.usage.main?.primary?.remaining, 83)
        XCTAssertFalse(store.refreshing)
    }
    func testDiagnosticsUseOnlyAcceptedExecutableMetadataAcrossExpiryAndFailure() async throws {
        let clock = Clock(), gate = FetchGate()
        let store = try store(gate, now: { clock.date })
        store.language = .en
        XCTAssertTrue(store.diagnostics.contains("Executable: Not yet verified"))
        let initialCalls = await gate.calls
        XCTAssertEqual(initialCalls, 0)
        store.refresh(); await gate.waitForStart()
        XCTAssertTrue(store.diagnostics.contains("Executable: Not yet verified"))
        let accepted = try snapshot(fetchedAt: clock.date)
        await gate.finish(.success(accepted)); await store.waitForRefresh()
        let executableLine = "Executable: " + accepted.executable
        XCTAssertTrue(store.diagnostics.contains(executableLine))
        clock.date = clock.date.addingTimeInterval(331)
        store.updateFreshness()
        XCTAssertNil(store.snapshot)
        XCTAssertTrue(store.diagnostics.contains(executableLine))
        XCTAssertFalse(store.diagnostics.contains("prolite"))
        store.refresh(); await gate.waitForStart()
        await gate.finish(.failure(ClientError.accountChanged)); await store.waitForRefresh()
        XCTAssertTrue(store.diagnostics.contains(executableLine))
        XCTAssertFalse(store.diagnostics.contains("prolite"))
        let finalCalls = await gate.calls
        XCTAssertEqual(finalCalls, 2)
    }
    func testRefreshDiagnosticsAreBoundedAccountFreeAndDoNotDriveScheduling() async throws {
        let clock = Clock(), gate = FetchGate()
        let store = try store(gate, now: { clock.date })
        defer { store.shutdown() }
        let firstDeadline = try XCTUnwrap(store.nextRefreshAt)
        store.refreshIfDue()
        XCTAssertTrue(store.refreshDiagnostics.contains("automatic not-due"))
        XCTAssertTrue(store.refreshDiagnostics.contains("deltaMs=-300000.0"))
        XCTAssertTrue(store.refreshDiagnostics.contains("Z automatic not-due"))
        let beforeDueCalls = await gate.calls
        XCTAssertEqual(beforeDueCalls, 0)
        clock.date = firstDeadline
        store.refreshIfDue(); await gate.waitForStart()
        XCTAssertTrue(store.refreshDiagnostics.contains("automatic admitted"))
        XCTAssertTrue(store.refreshDiagnostics.contains("automatic fetch-started"))
        await gate.finish(.success(try snapshot(plan: "private-account-metadata", fetchedAt: clock.date)))
        await store.waitForRefresh()
        XCTAssertTrue(store.refreshDiagnostics.contains("automatic accepted/published"))
        XCTAssertTrue(store.refreshDiagnostics.contains("automatic completed"))
        XCTAssertFalse(store.refreshDiagnostics.contains("private-account-metadata"))
        XCTAssertFalse(store.refreshDiagnostics.contains("/Applications/"))
        let nextDeadline = store.nextRefreshAt
        for _ in 0..<20 { store.refreshIfDue(); _ = store.refreshDiagnostics }
        XCTAssertEqual(store.refreshDiagnostics.split(separator: "\n").count, 13)
        XCTAssertEqual(store.nextRefreshAt, nextDeadline)
        let calls = await gate.calls
        XCTAssertEqual(calls, 1)
        XCTAssertFalse(store.refreshing)
    }
    func testFailuresHideAccountValuesAndPreserveLastSuccess() async throws {
        for failure in [ClientError.accountChanged, .signedOut, .apiKey, .timeout, .notFound, .unsupported, .malformed, .server(-32000)] {
            let gate = FetchGate(); let store = try store(gate)
            store.refresh(); await gate.waitForStart()
            let result = try snapshot(usageJSON: #"{"rateLimits":{"primary":{"usedPercent":17},"credits":{"hasCredits":true,"balance":"synthetic-balance"}},"rateLimitResetCredits":{"availableCount":3}}"#)
            await gate.finish(.success(result)); await store.waitForRefresh()
            let date = store.lastUsageAt
            store.refresh(); await gate.waitForStart()
            XCTAssertNotNil(store.visibleSnapshot)
            XCTAssertTrue(store.statusDescription.contains("previous verified data"))
            await gate.finish(.failure(failure)); await store.waitForRefresh()
            XCTAssertNil(store.snapshot)
            XCTAssertNil(store.visibleSnapshot)
            XCTAssertEqual(store.lastUsageAt, date)
            XCTAssertEqual(store.lastVerifiedAt, date)
            XCTAssertEqual(store.menuTitle, "—")
            XCTAssertNotNil(store.error)
            XCTAssertTrue(store.stale)
            XCTAssertFalse(store.diagnostics.contains("prolite"))
            XCTAssertFalse(store.diagnostics.contains("synthetic-balance"))
            XCTAssertTrue(store.diagnostics.contains("Account kind: Unavailable / redacted"))
        }
    }
    func testCancelledUncooperativeFetchCannotPublishOrOverlap() async throws {
        let gate = FetchGate(); let store = try store(gate)
        store.refresh(); await gate.waitForStart()
        store.cancelRefresh()
        store.refresh()
        let calls = await gate.calls; XCTAssertEqual(calls, 1)
        await gate.finish(.success(try snapshot(plan: "old"))); await store.waitForRefresh()
        XCTAssertNil(store.snapshot)
        XCTAssertNil(store.error)
        store.refresh(); await gate.waitForStart()
        await gate.finish(.success(try snapshot(plan: "new"))); await store.waitForRefresh()
        XCTAssertEqual(store.snapshot?.plan, "new")
    }
    func testShutdownSuppressesLateFailureAndFurtherRefresh() async throws {
        let gate = FetchGate(); let store = try store(gate)
        store.refresh(); await gate.waitForStart(); store.shutdown()
        await gate.finish(.failure(ClientError.timeout)); await store.waitForRefresh()
        store.refresh()
        let calls = await gate.calls; XCTAssertEqual(calls, 1)
        XCTAssertNil(store.error)
        XCTAssertFalse(store.refreshing)
    }
    func testRecoveryClearsErrorAndMissingPercentageHasNoFakeValue() async throws {
        let gate = FetchGate(); let store = try store(gate)
        store.refresh(); await gate.waitForStart(); await gate.finish(.failure(ClientError.timeout)); await store.waitForRefresh()
        XCTAssertEqual(store.menuTitle, "—")
        store.refresh(); await gate.waitForStart(); await gate.finish(.success(try snapshot())); await store.waitForRefresh()
        XCTAssertNil(store.error)
        XCTAssertTrue(store.isStale(at: Date().addingTimeInterval(3600)))
    }
    func testDiagnosticsAllowlistAndUsefulOptionalMetadata() async throws {
        let gate = FetchGate(); let store = try store(gate)
        store.refresh(); await gate.waitForStart()
        await gate.finish(.success(try snapshot(plan: "fixture@example.invalid"))); await store.waitForRefresh()
        let copied = store.diagnostics
        XCTAssertFalse(copied.contains("fixture@example.invalid"))
        XCTAssertTrue(copied.contains("Account kind: chatgpt"))
        XCTAssertTrue(copied.contains("Buckets: 1"))
        XCTAssertTrue(copied.contains("durationMinutes=300"))
        XCTAssertTrue(copied.contains("secondary=absent"))
    }
    func testAgeHidesValuesLocallyWithoutAnotherFetch() async throws {
        let clock = Clock(); let gate = FetchGate(); let store = try store(gate, now: { clock.date })
        store.refresh(); await gate.waitForStart()
        await gate.finish(.success(try snapshot(fetchedAt: clock.date))); await store.waitForRefresh()
        clock.date.addTimeInterval(331)
        XCTAssertNil(store.visibleSnapshot)
        XCTAssertEqual(store.menuTitle, "—")
        store.updateFreshness()
        XCTAssertNil(store.snapshot)
        XCTAssertTrue(store.error?.contains("expired") == true)
        XCTAssertNotNil(store.lastUsageAt)
        let calls = await gate.calls; XCTAssertEqual(calls, 1)
    }
    func testExpiryDuringOrdinaryRefreshRemovesPreviousData() async throws {
        let clock = Clock(); let gate = FetchGate(); let store = try store(gate, now: { clock.date })
        store.refresh(); await gate.waitForStart()
        await gate.finish(.success(try snapshot(fetchedAt: clock.date))); await store.waitForRefresh()
        store.refresh(); await gate.waitForStart()
        XCTAssertNotNil(store.visibleSnapshot)
        clock.date.addTimeInterval(331); store.updateFreshness()
        XCTAssertNil(store.visibleSnapshot)
        XCTAssertEqual(store.menuTitle, "…")
        await gate.finish(.success(try snapshot(plan: "fresh", fetchedAt: clock.date))); await store.waitForRefresh()
        XCTAssertEqual(store.visibleSnapshot?.plan, "fresh")
        XCTAssertNil(store.error)
    }
    func testNoWindowReadReplacesUsageAndDoesNotBecomeAMeasurement() async throws {
        let gate = FetchGate(); let store = try store(gate)
        store.refresh(); await gate.waitForStart(); await gate.finish(.success(try snapshot())); await store.waitForRefresh()
        let lastUsage = store.lastUsageAt
        store.refresh(); await gate.waitForStart()
        let empty = try snapshot(plan: "unknown-plan", usageJSON: #"{"rateLimitResetCredits":{"availableCount":3}}"#)
        await gate.finish(.success(empty)); await store.waitForRefresh()
        XCTAssertEqual(store.visibleSnapshot?.plan, "unknown-plan")
        XCTAssertEqual(store.visibleSnapshot?.usage.rateLimitResetCredits?.availableCount, 3)
        XCTAssertEqual(store.menuTitle, "—")
        XCTAssertEqual(store.lastUsageAt, lastUsage)
        XCTAssertEqual(store.lastVerifiedAt, empty.fetchedAt)
        XCTAssertNil(store.error)
        XCTAssertTrue(store.statusDescription.contains("unavailable"))
    }
    func testUnknownWindowPercentageKeepsItsSlotAndMenuMatchesDetails() async throws {
        let gate = FetchGate(); let store = try store(gate)
        store.refresh(); await gate.waitForStart()
        await gate.finish(.success(try snapshot(usageJSON: #"{"rateLimits":{"primary":{"usedPercent":99}},"rateLimitsByLimitId":{"future":{"primary":{"windowDurationMins":77},"secondary":{"usedPercent":30,"windowDurationMins":300}}}}"#)))
        await store.waitForRefresh()
        XCTAssertEqual(store.menuTitle, "— · " + UsageFormatting.percent(70))
        XCTAssertTrue(store.statusDescription.contains("77-minute limit: unavailable"))
        XCTAssertEqual(store.visibleSnapshot?.usage.buckets.first?.id, "future")
    }
    func testFailureBackoffCapManualBypassAndSuccessReset() async throws {
        let clock = Clock(); let gate = FetchGate(); let store = try store(gate, now: { clock.date })
        for expected in [300.0, 600, 1200, 1800, 1800] {
            store.refresh(); await gate.waitForStart()
            await gate.finish(.failure(ClientError.timeout)); await store.waitForRefresh()
            XCTAssertEqual(store.nextRefreshDelay, expected)
            XCTAssertEqual(store.nextRefreshAt, clock.date.addingTimeInterval(expected))
            store.refreshIfDue()
            XCTAssertFalse(store.refreshing)
        }
        // Explicit refresh bypasses a not-yet-due retry.
        store.refresh(); await gate.waitForStart()
        await gate.finish(.success(try snapshot(fetchedAt: clock.date))); await store.waitForRefresh()
        XCTAssertEqual(store.nextRefreshDelay, 300)
        XCTAssertNil(store.error)
        clock.date.addTimeInterval(300)
        store.refreshIfDue(); await gate.waitForStart()
        for _ in 0..<20 { store.refreshIfDue() }
        let calls = await gate.calls; XCTAssertEqual(calls, 7)
        await gate.finish(.success(try snapshot(fetchedAt: clock.date))); await store.waitForRefresh()
        store.shutdown()
        XCTAssertNil(store.nextRefreshAt)
    }
    func testFreshnessTimerPublishesWithoutNetworkRefresh() async throws {
        let name = "CodexUsage.TimerTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(1, forKey: "refreshMinutes")
        let value = try snapshot(fetchedAt: Date().addingTimeInterval(-89.5))
        let store = UsageStore(defaults: defaults, fetch: { value })
        defer { store.shutdown() }
        store.refresh(); await store.waitForRefresh()
        XCTAssertNotNil(store.snapshot)
        let expired = expectation(description: "local expiry published")
        let observation = store.$snapshot.dropFirst().sink { if $0 == nil { expired.fulfill() } }
        await fulfillment(of: [expired], timeout: 3)
        withExtendedLifetime(observation) {}
        XCTAssertNil(store.visibleSnapshot)
        XCTAssertFalse(store.refreshing)
    }

    func testInitialDeadlineUsesPersistedSupportedIntervalOrFiveMinuteDefault() throws {
        for saved in [nil, 0, 1, 5, 15, 30, 99] as [Int?] {
            let name = "CodexUsage.InitialDeadline." + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            if let saved { defaults.set(saved, forKey: "refreshMinutes") }
            let clock = Clock()
            let store = UsageStore(defaults: defaults, schedulingEnabled: false, now: { clock.date },
                                   fetch: { throw ClientError.notFound })
            defer { store.shutdown() }
            let expected = saved.flatMap { [1, 5, 15, 30].contains($0) ? $0 : nil } ?? 5
            XCTAssertEqual(store.interval, expected)
            XCTAssertEqual(store.nextRefreshAt, clock.date.addingTimeInterval(Double(expected * 60)))
            XCTAssertFalse(store.refreshing)
            XCTAssertNil(store.lastVerifiedAt)
        }
    }

    func testLaunchAutomaticAndManualCompletionKeepFiveMinuteCadenceAndPublish() async throws {
        let clock = Clock(); let gate = FetchGate(); let store = try store(gate, now: { clock.date })
        defer { store.shutdown() }
        // AppDelegate explicitly requests the first launch read, before the initial deadline.
        store.refresh(); await gate.waitForStart()
        clock.date.addTimeInterval(20)
        await gate.finish(.success(try snapshot(used: 17, fetchedAt: clock.date)))
        await store.waitForRefresh()
        XCTAssertEqual(store.nextRefreshAt, clock.date.addingTimeInterval(300))
        clock.date.addTimeInterval(299)
        store.refreshIfDue()
        XCTAssertFalse(store.refreshing)
        clock.date.addTimeInterval(1)
        store.refreshIfDue(); await gate.waitForStart()
        for _ in 0..<20 { store.refreshIfDue(); store.refresh() }
        var calls = await gate.calls; XCTAssertEqual(calls, 2)
        clock.date.addTimeInterval(15)
        await gate.finish(.success(try snapshot(used: 31, fetchedAt: clock.date)))
        await store.waitForRefresh()
        XCTAssertEqual(store.visibleSnapshot?.usage.main?.primary?.remaining, 69)
        XCTAssertEqual(store.menuTitle, store.localizer.percent(69))
        XCTAssertEqual(store.lastVerifiedAt, clock.date)
        XCTAssertEqual(store.lastUsageAt, clock.date)
        XCTAssertEqual(store.nextRefreshAt, clock.date.addingTimeInterval(300))
        store.refreshIfDue()
        XCTAssertFalse(store.refreshing)
        clock.date.addTimeInterval(40)
        store.refresh(); await gate.waitForStart()
        clock.date.addTimeInterval(10)
        await gate.finish(.success(try snapshot(used: 40, fetchedAt: clock.date)))
        await store.waitForRefresh()
        XCTAssertEqual(store.menuTitle, store.localizer.percent(60))
        XCTAssertEqual(store.nextRefreshAt, clock.date.addingTimeInterval(300))
        calls = await gate.calls; XCTAssertEqual(calls, 3)
    }

    func testAutomaticBackoffRecoveryAndWakeDueGateForEverySupportedInterval() async throws {
        for interval in [1, 5, 15, 30] {
            let clock = Clock(); let gate = FetchGate(); let store = try store(gate, now: { clock.date })
            defer { store.shutdown() }
            store.interval = interval
            let base = Double(interval * 60)
            for failure in 1...6 {
                let due = try XCTUnwrap(store.nextRefreshAt)
                clock.date = due.addingTimeInterval(-1)
                // Wake observer and timer enter the same due gate.
                store.refreshIfDue()
                XCTAssertFalse(store.refreshing)
                clock.date = due.addingTimeInterval(60) // a wake after the deadline
                store.refreshIfDue(); await gate.waitForStart()
                for _ in 0..<10 { store.refreshIfDue() }
                let calls = await gate.calls; XCTAssertEqual(calls, failure)
                clock.date.addTimeInterval(7)
                await gate.finish(.failure(ClientError.timeout)); await store.waitForRefresh()
                let delay = min(base * pow(2, Double(failure - 1)), 1800)
                XCTAssertEqual(store.nextRefreshDelay, delay)
                XCTAssertEqual(store.nextRefreshAt, clock.date.addingTimeInterval(delay))
                XCTAssertNil(store.visibleSnapshot)
            }
            clock.date = try XCTUnwrap(store.nextRefreshAt)
            store.refreshIfDue(); await gate.waitForStart()
            clock.date.addTimeInterval(9)
            await gate.finish(.success(try snapshot(fetchedAt: clock.date))); await store.waitForRefresh()
            XCTAssertNil(store.error)
            XCTAssertEqual(store.nextRefreshDelay, base)
            XCTAssertEqual(store.nextRefreshAt, clock.date.addingTimeInterval(base))
            let calls = await gate.calls; XCTAssertEqual(calls, 7)
        }
    }

    func testCancelledAutomaticReadAndInFlightIntervalChangeRearmAfterCleanup() async throws {
        let clock = Clock(); let gate = FetchGate(); let store = try store(gate, now: { clock.date })
        defer { store.shutdown() }
        clock.date = try XCTUnwrap(store.nextRefreshAt)
        store.refreshIfDue(); await gate.waitForStart()
        store.interval = 15
        store.cancelRefresh()
        clock.date.addTimeInterval(1000)
        for _ in 0..<20 { store.refreshIfDue(); store.refresh() }
        XCTAssertTrue(store.refreshing)
        var calls = await gate.calls; XCTAssertEqual(calls, 1)
        await gate.finish(.success(try snapshot(plan: "cancelled", fetchedAt: clock.date)))
        await store.waitForRefresh()
        XCTAssertNil(store.snapshot)
        XCTAssertNil(store.lastVerifiedAt)
        XCTAssertNil(store.error)
        XCTAssertFalse(store.refreshing)
        XCTAssertEqual(store.nextRefreshAt, clock.date.addingTimeInterval(900))
        clock.date = try XCTUnwrap(store.nextRefreshAt)
        store.refreshIfDue(); await gate.waitForStart()
        await gate.finish(.success(try snapshot(plan: "accepted", fetchedAt: clock.date)))
        await store.waitForRefresh()
        XCTAssertEqual(store.visibleSnapshot?.plan, "accepted")
        XCTAssertEqual(store.nextRefreshAt, clock.date.addingTimeInterval(900))
        calls = await gate.calls; XCTAssertEqual(calls, 2)
    }

    func testThirtySecondLocalTicksExpireDataWithoutFetchingOrRescheduling() async throws {
        let clock = Clock(); let gate = FetchGate(); let store = try store(gate, now: { clock.date })
        defer { store.shutdown() }
        store.refresh(); await gate.waitForStart()
        await gate.finish(.success(try snapshot(fetchedAt: clock.date))); await store.waitForRefresh()
        let deadline = store.nextRefreshAt
        for tick in 1...11 {
            clock.date.addTimeInterval(30)
            store.updateFreshness()
            _ = store.menuTitle
            _ = store.statusDescription
            XCTAssertEqual(store.nextRefreshAt, deadline)
            XCTAssertFalse(store.refreshing)
            XCTAssertEqual(store.visibleSnapshot != nil, tick < 11)
        }
        XCTAssertNil(store.snapshot)
        let calls = await gate.calls; XCTAssertEqual(calls, 1)
    }

    func testQueuedTimerCallbackPreservesNewIntervalTimerAndCannotEscapeShutdown() async throws {
        let name = "CodexUsage.QueuedTimer." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let clock = Clock(), gate = FetchGate()
        let store = UsageStore(defaults: defaults, now: { clock.date }, fetch: { try await gate.fetch() })
        defer { store.shutdown() }
        func timer() -> Timer? { Mirror(reflecting: store).children.first { $0.label == "timer" }?.value as? Timer }
        let original = try XCTUnwrap(timer())
        original.fire() // Its MainActor task is queued behind this synchronous interval change.
        store.interval = 15
        let replacement = try XCTUnwrap(timer())
        for _ in 0..<100 {
            if store.refreshDiagnostics.contains("timer not-due") { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(store.refreshDiagnostics.contains("timer not-due"), "The queued production callback must actually run")
        XCTAssertTrue(timer() === replacement)
        XCTAssertTrue(replacement.isValid)
        XCTAssertFalse(original.isValid)
        XCTAssertEqual(store.nextRefreshAt, clock.date.addingTimeInterval(900))
        replacement.fire()
        store.shutdown()
        for _ in 0..<100 {
            if store.refreshDiagnostics.contains("timer not-due; deltaMs=none") { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(store.refreshDiagnostics.contains("timer not-due; deltaMs=none"))
        XCTAssertFalse(try XCTUnwrap(timer()).isValid)
        XCTAssertNil(store.nextRefreshAt)
        XCTAssertFalse(store.refreshing)
        let calls = await gate.calls
        XCTAssertEqual(calls, 0)
    }

    func testClockRollbackRearmsOriginalDeadlineAndLateWakeCoalesces() async throws {
        let name = "CodexUsage.ClockChange." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let clock = Clock(), gate = FetchGate()
        let started = expectation(description: "one late automatic read")
        let store = UsageStore(defaults: defaults, now: { clock.date },
                               fetch: { try await gate.fetch { started.fulfill() } })
        defer { store.shutdown() }
        func timer() -> Timer? { Mirror(reflecting: store).children.first { $0.label == "timer" }?.value as? Timer }
        let deadline = try XCTUnwrap(store.nextRefreshAt), original = try XCTUnwrap(timer())
        clock.date.addTimeInterval(-3600)
        original.fire()
        for _ in 0..<100 {
            if timer() !== original { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let replacement = try XCTUnwrap(timer())
        XCTAssertFalse(original.isValid)
        XCTAssertTrue(replacement !== original && replacement.isValid)
        XCTAssertEqual(store.nextRefreshAt, deadline)
        XCTAssertGreaterThan(replacement.fireDate.timeIntervalSinceNow, 3890)
        var calls = await gate.calls
        XCTAssertEqual(calls, 0)
        // A late native callback and the real process-local wake observer share one gate.
        clock.date = deadline.addingTimeInterval(3600)
        replacement.fire()
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        await fulfillment(of: [started], timeout: 3)
        guard store.refreshing else { XCTFail("Due callbacks did not start retrieval"); return }
        for _ in 0..<100 {
            if store.refreshDiagnostics.contains("timer due;") && store.refreshDiagnostics.contains("wake due;") { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(store.refreshDiagnostics.contains("timer due;"), "The native timer callback must be reached")
        XCTAssertTrue(store.refreshDiagnostics.contains("wake due;"), "The wake observer must be reached, not inferred from the timer's fetch")
        for _ in 0..<20 { store.refreshIfDue(); store.refresh() }
        clock.date.addTimeInterval(10)
        await gate.finish(.success(try snapshot(fetchedAt: clock.date)))
        await store.waitForRefresh()
        calls = await gate.calls
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(store.nextRefreshAt, clock.date.addingTimeInterval(300))
        XCTAssertTrue(try XCTUnwrap(timer()).isValid)
        XCTAssertFalse(replacement.isValid)
        XCTAssertNotNil(store.visibleSnapshot)
    }

    func testEarlyFreshnessOneShotRearmsOriginalExpiryWithoutFetching() async throws {
        let name = "CodexUsage.EarlyExpiryTimer." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let clock = Clock(), gate = FetchGate()
        let store = UsageStore(defaults: defaults, now: { clock.date }, fetch: { try await gate.fetch() })
        defer { store.shutdown() }
        store.refresh(); await gate.waitForStart()
        let accepted = try snapshot(fetchedAt: clock.date)
        await gate.finish(.success(accepted)); await store.waitForRefresh()
        func timer(_ name: String) -> Timer? {
            Mirror(reflecting: store).children.first { $0.label == name }?.value as? Timer
        }
        let automatic = try XCTUnwrap(timer("timer"))
        let automaticDeadline = store.nextRefreshAt
        let original = try XCTUnwrap(timer("freshnessTimer"))
        let expiry = accepted.fetchedAt.addingTimeInterval(330)
        clock.date = expiry.addingTimeInterval(-0.25)
        original.fireDate = Date().addingTimeInterval(0.02)
        // Only inspect local fixture timer identity while its real callback runs.
        // A bounded wait fails explicitly if the early callback is simply lost.
        for _ in 0..<100 {
            if let current = timer("freshnessTimer"), current !== original { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let replacement = try XCTUnwrap(timer("freshnessTimer"))
        guard replacement !== original else {
            XCTFail("Early expiry callback must rearm local invalidation")
            return
        }
        XCTAssertFalse(original.isValid)
        XCTAssertTrue(replacement.isValid)
        XCTAssertNotNil(store.visibleSnapshot)
        XCTAssertEqual(store.lastVerifiedAt, accepted.fetchedAt)
        XCTAssertEqual(store.nextRefreshAt, automaticDeadline)
        XCTAssertTrue(timer("timer") === automatic)
        let expired = expectation(description: "original expiry clears snapshot")
        let observation = store.$snapshot.dropFirst().sink { if $0 == nil { expired.fulfill() } }
        clock.date = expiry
        replacement.fireDate = Date().addingTimeInterval(0.02)
        await fulfillment(of: [expired], timeout: 3)
        withExtendedLifetime(observation) {}
        XCTAssertNil(store.snapshot)
        XCTAssertEqual(store.lastVerifiedAt, accepted.fetchedAt)
        XCTAssertEqual(store.nextRefreshAt, automaticDeadline)
        XCTAssertTrue(timer("timer") === automatic)
        XCTAssertFalse(replacement.isValid)
        let calls = await gate.calls
        XCTAssertEqual(calls, 1)
    }

    func testEarlyNativeOneShotRearmsOriginalDeadlineWithoutEarlyRead() async throws {
        let name = "CodexUsage.EarlyAutomaticTimer." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let clock = Clock(), gate = FetchGate()
        let rearmed = expectation(description: "early native callback rearms original deadline")
        let started = expectation(description: "due native callback starts exactly one read")
        let store = UsageStore(defaults: defaults, now: { clock.date }, fetch: {
            try await gate.fetch(onStart: { started.fulfill() })
        })
        defer { store.shutdown() }
        func timer() -> Timer? {
            Mirror(reflecting: store).children.first { $0.label == "timer" }?.value as? Timer
        }
        let original = try XCTUnwrap(timer())
        let deadline = try XCTUnwrap(store.nextRefreshAt)
        clock.date = deadline.addingTimeInterval(-0.000343)
        var earlyTimer: Timer?
        let observation = store.objectWillChange.sink {
            MainActor.assumeIsolated {
                guard earlyTimer == nil, let replacement = timer(), replacement !== original else { return }
                earlyTimer = replacement
                XCTAssertTrue(replacement.isValid)
                XCTAssertFalse(store.refreshing)
                XCTAssertEqual(store.nextRefreshAt, deadline)
                // Hold only this fixture's replacement timer for inspection, then
                // let its actual run-loop callback fire after advancing the clock.
                replacement.fireDate = Date().addingTimeInterval(10)
                rearmed.fulfill()
            }
        }
        original.fireDate = Date().addingTimeInterval(0.02)
        await fulfillment(of: [rearmed], timeout: 3)
        observation.cancel()
        let replacement = try XCTUnwrap(earlyTimer)
        XCTAssertFalse(original.isValid)
        XCTAssertTrue(replacement.isValid)
        XCTAssertEqual(store.nextRefreshAt, deadline)
        XCTAssertTrue(store.refreshDiagnostics.contains("timer not-due"))
        let earlyCalls = await gate.calls
        XCTAssertEqual(earlyCalls, 0)
        clock.date = deadline
        replacement.fireDate = Date().addingTimeInterval(0.02)
        await fulfillment(of: [started], timeout: 3)
        let calls = await gate.calls
        guard calls == 1 else {
            XCTFail("Due callback must start exactly one read; got \(calls)")
            return
        }
        await gate.finish(.success(try snapshot(fetchedAt: clock.date)))
        await store.waitForRefresh()
        XCTAssertEqual(store.lastVerifiedAt, deadline)
        XCTAssertEqual(store.nextRefreshAt, deadline.addingTimeInterval(300))
        XCTAssertTrue(try XCTUnwrap(timer()).isValid)
        XCTAssertTrue(store.refreshDiagnostics.contains("timer accepted/published"))
    }

    func testNativeOneShotRunLoopTimersStartPublishAndRearmWithoutPresentationInterference() async throws {
        let name = "CodexUsage.NativeAutomaticTimer." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let clock = Clock(); let gate = FetchGate()
        let first = expectation(description: "first automatic native callback starts fetch")
        let second = expectation(description: "rearmed native callback starts fetch")
        let store = UsageStore(defaults: defaults, now: { clock.date }, fetch: {
            let started = await gate.calls == 0 ? first : second
            return try await gate.fetch(onStart: { started.fulfill() })
        })
        defer { store.shutdown() }
        // Test-only reflection lets the actual registered Foundation timer run in milliseconds,
        // without a production timer seam, manual Refresh, or a five-minute/account wait.
        func timer() throws -> Timer {
            let value = Mirror(reflecting: store).children.first { $0.label == "timer" }?.value
            return try XCTUnwrap(value as? Timer)
        }
        let original = try timer()
        XCTAssertTrue(original.isValid)
        XCTAssertEqual(original.fireDate.timeIntervalSince(clock.date), 300, accuracy: 0.1)
        let deadline = store.nextRefreshAt
        let appearance = AppAppearancePreferences(defaults: defaults)
        for language in AppLanguage.allCases {
            store.language = language; store.refreshPresentationLocale()
            for choice in AppAppearance.allCases { appearance.select(choice) }
        }
        await Task.yield()
        XCTAssertEqual(store.nextRefreshAt, deadline)
        XCTAssertTrue(try timer() === original)
        XCTAssertTrue(original.isValid)
        clock.date = try XCTUnwrap(deadline)
        original.fireDate = Date().addingTimeInterval(0.02)
        await fulfillment(of: [first], timeout: 3)
        let firstCalls = await gate.calls
        guard firstCalls == 1 else {
            XCTFail("First automatic callback must start exactly one fetch; got \(firstCalls)")
            return
        }
        await gate.waitForStart()
        XCTAssertFalse(original.isValid)
        clock.date.addTimeInterval(12)
        await gate.finish(.success(try snapshot(used: 23, fetchedAt: clock.date)))
        await store.waitForRefresh()
        XCTAssertEqual(store.lastVerifiedAt, clock.date)
        XCTAssertEqual(store.visibleSnapshot?.usage.main?.primary?.remaining, 77)
        XCTAssertEqual(store.menuTitle, store.localizer.percent(77))
        XCTAssertEqual(store.nextRefreshAt, clock.date.addingTimeInterval(300))
        let rearmed = try timer()
        XCTAssertFalse(rearmed === original)
        XCTAssertTrue(rearmed.isValid)
        XCTAssertEqual(rearmed.fireDate.timeIntervalSinceNow, 300, accuracy: 1)
        clock.date = try XCTUnwrap(store.nextRefreshAt)
        rearmed.fireDate = Date().addingTimeInterval(0.02)
        await fulfillment(of: [second], timeout: 3)
        let secondCalls = await gate.calls
        guard secondCalls == 2 else {
            XCTFail("Rearmed automatic callback must start exactly one more fetch; got \(secondCalls)")
            return
        }
        await gate.waitForStart()
        await gate.finish(.success(try snapshot(used: 32, fetchedAt: clock.date)))
        await store.waitForRefresh()
        XCTAssertEqual(store.visibleSnapshot?.usage.main?.primary?.remaining, 68)
        XCTAssertTrue(try timer().isValid)
        XCTAssertEqual(store.nextRefreshAt, clock.date.addingTimeInterval(300))
    }
}
