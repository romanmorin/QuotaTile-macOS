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
                                  clock: UsageStoreTests.Clock? = nil) throws -> UsageStore {
    let name = "CodexUsage.ExtensionTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    testCase.addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
    return UsageStore(defaults: defaults, schedulingEnabled: false, now: { clock?.date ?? Date() },
                      instant: { clock?.instant ?? .now }, fetch: { try await gate.fetch() })
}

@MainActor final class UsageStoreTests: XCTestCase {
    final class Clock {
        var date = Date()
        var instant = ContinuousClock.now
        func advance(_ seconds: TimeInterval) {
            date.addTimeInterval(seconds)
            instant += .seconds(seconds)
        }
        func advance(to target: ContinuousClock.Instant) {
            date.addTimeInterval(instant.duration(to: target) / .seconds(1))
            instant = target
        }
    }
    func snapshot(plan: String = "prolite", used: Int = 17, clock: Clock? = nil, usageJSON: String? = nil) throws -> Snapshot {
        let account = try RPC.decode(AccountResponse.self, data: JSONSerialization.data(withJSONObject: ["account": ["type": "chatgpt", "planType": plan]]))
        let usage = try RPC.decode(UsageResponse.self, data: Data((usageJSON ?? "{\"rateLimits\":{\"primary\":{\"usedPercent\":\(used),\"windowDurationMins\":300}}}").utf8))
        return Snapshot(account: try XCTUnwrap(account.account), usage: usage, fetchedAt: clock?.date ?? Date(),
                        acquiredAt: clock?.instant ?? .now, executable: "/Applications/Codex.app/Contents/Resources/codex",
                        version: "codex-cli 0.test")
    }
    func store(_ gate: FetchGate, clock: Clock? = nil) throws -> UsageStore {
        try isolatedUsageStore(gate, testCase: self, clock: clock)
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
        let store = try store(gate, clock: clock)
        store.language = .en
        XCTAssertTrue(store.diagnostics.contains("Executable: Not yet verified"))
        let initialCalls = await gate.calls
        XCTAssertEqual(initialCalls, 0)
        store.refresh(); await gate.waitForStart()
        XCTAssertTrue(store.diagnostics.contains("Executable: Not yet verified"))
        let accepted = try snapshot(clock: clock)
        await gate.finish(.success(accepted)); await store.waitForRefresh()
        let executableLine = "Executable: " + accepted.executable
        XCTAssertTrue(store.diagnostics.contains(executableLine))
        clock.advance(331)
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
        let store = try store(gate, clock: clock)
        defer { store.shutdown() }
        let firstDeadline = try XCTUnwrap(store.nextRefreshAt)
        store.refreshIfDue()
        XCTAssertTrue(store.refreshDiagnostics.contains("automatic not-due"))
        XCTAssertTrue(store.refreshDiagnostics.contains("deltaMs=-300000.0"))
        XCTAssertTrue(store.refreshDiagnostics.contains("Z automatic not-due"))
        let beforeDueCalls = await gate.calls
        XCTAssertEqual(beforeDueCalls, 0)
        clock.advance(to: firstDeadline)
        store.refreshIfDue(); await gate.waitForStart()
        XCTAssertTrue(store.refreshDiagnostics.contains("automatic admitted"))
        XCTAssertTrue(store.refreshDiagnostics.contains("automatic fetch-started"))
        await gate.finish(.success(try snapshot(plan: "private-account-metadata", clock: clock)))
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
    func testUserIDChangeClearsPreviousUsageWithoutExposingIdentifiers() async throws {
        let gate = FetchGate()
        let store = try store(gate)
        defer { store.shutdown() }
        let first = Data(#"{"account":{"type":"chatgpt","planType":"plus","email":null},"userId":"synthetic-user-A"}"#.utf8)
        let changed = Data(#"{"account":{"type":"chatgpt","planType":"plus","email":null},"userId":"synthetic-user-B"}"#.utf8)
        let limits = Data(#"{"accountId":"synthetic-workspace","rateLimits":{"primary":{"usedPercent":25}}}"#.utf8)
        func refresh(closing: Data) async {
            store.refresh()
            await gate.waitForStart()
            let result = Result {
                try SnapshotReader.read(executable: "/test/codex", version: "codex-cli 0.1.0") { id, method, _ in
                    if method == "account/rateLimits/read" { return limits }
                    return id == 2 ? first : closing
                }
            }
            await gate.finish(result)
            await store.waitForRefresh()
            let outputs = [String(reflecting: store.snapshot), store.error ?? "", store.diagnostics, store.supportDiagnostics]
            for output in outputs {
                XCTAssertFalse(output.contains("synthetic-user"))
                XCTAssertFalse(output.contains("synthetic-workspace"))
            }
        }
        await refresh(closing: first)
        let measured = try XCTUnwrap(store.lastUsageAt)
        XCTAssertEqual(store.visibleSnapshot?.usage.main?.primary?.remaining, 75)
        await refresh(closing: changed)
        XCTAssertNil(store.snapshot)
        XCTAssertNil(store.visibleSnapshot)
        XCTAssertEqual(store.menuTitle, "—")
        XCTAssertEqual(store.error, store.localizer.clientError(.accountChanged))
        XCTAssertEqual(store.lastUsageAt, measured)
        XCTAssertEqual(store.lastVerifiedAt, measured)
    }
    func testRestrictionTitlesAndMeasuredValuesRespectBucketScope() async throws {
        let gate = FetchGate()
        let store = try store(gate)
        defer { store.shutdown() }
        store.language = .en
        let window = #""primary":{"usedPercent":25,"windowDurationMins":300,"resetsAt":1}"#
        let credits = #""credits":{"hasCredits":true,"balance":"42"}"#
        for (allowed, cap, title) in [
            ("true", "false", "75%"), ("null", "null", "75%"),
            ("false", "null", "⚠︎ Plan limited"), ("true", "true", "⚠︎ Spend cap"),
            ("false", "true", "⚠︎ Plan + cap")
        ] {
            let json = #"{"ordinaryUsageAllowed":\#(allowed),"rateLimits":{\#(window),\#(credits),"spendControlReached":\#(cap)}}"#
            let value = try snapshot(usageJSON: json)
            store.refresh()
            await gate.waitForStart()
            await gate.finish(.success(value))
            await store.waitForRefresh()
            XCTAssertEqual(store.menuTitle, title)
            XCTAssertEqual(MenuRenderer.requiresSystemColors(store: store, highlighted: false, increasedContrast: false), title != "75%")
            XCTAssertEqual(store.visibleSnapshot?.usage.main?.primary?.remaining, 75)
            XCTAssertEqual(store.visibleSnapshot?.usage.main?.credits?.balance, "42")
            XCTAssertEqual(store.lastUsageAt, value.fetchedAt)
            XCTAssertEqual(store.statusDescription.contains("Included usage blocked"), allowed == "false")
            XCTAssertEqual(store.statusDescription.contains("Spending limit reached"), cap == "true")
            XCTAssertTrue(store.statusDescription.contains(title == "75%" ? "75% remaining" : "75% unused"))
        }
        let otherOnly = #"{"rateLimits":{"spendControlReached":true},"rateLimitsByLimitId":{"codex":{\#(window)},"other":{"spendControlReached":true}}}"#
        store.refresh()
        await gate.waitForStart()
        await gate.finish(.success(try snapshot(usageJSON: otherOnly)))
        await store.waitForRefresh()
        XCTAssertEqual(store.menuTitle, "75%")
        XCTAssertFalse(store.statusDescription.contains("Spending limit"))
        let calls = await gate.calls
        XCTAssertEqual(calls, 6)
    }

    func testRestrictionsWithoutWindowsSurviveRefreshOnlyWhileVerified() async throws {
        let gate = FetchGate(), clock = Clock()
        let store = try store(gate, clock: clock)
        defer { store.shutdown() }
        store.language = .en
        for (json, title) in [
            (#"{"ordinaryUsageAllowed":false,"rateLimits":null}"#, "⚠︎ Plan limited"),
            (#"{"rateLimits":{"spendControlReached":true}}"#, "⚠︎ Spend cap")
        ] {
            let value = try snapshot(clock: clock, usageJSON: json)
            store.refresh()
            await gate.waitForStart()
            await gate.finish(.success(value))
            await store.waitForRefresh()
            XCTAssertEqual(store.menuTitle, title)
            XCTAssertNil(store.lastUsageAt)
            XCTAssertTrue(store.statusDescription.contains("No rate-limit windows"))
            store.refresh()
            await gate.waitForStart()
            XCTAssertEqual(store.menuTitle, title)
            XCTAssertTrue(store.statusDescription.contains("previous verified data"))
            clock.advance(331)
            store.updateFreshness()
            XCTAssertEqual(store.menuTitle, "…")
            XCTAssertEqual(store.statusDescription, "Checking current account usage")
            await gate.finish(.failure(ClientError.accountChanged))
            await store.waitForRefresh()
            XCTAssertEqual(store.menuTitle, "—")
            XCTAssertNil(store.visibleSnapshot)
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
        let gate = FetchGate(), clock = Clock()
        let store = try store(gate, clock: clock)
        store.refresh(); await gate.waitForStart(); await gate.finish(.failure(ClientError.timeout)); await store.waitForRefresh()
        XCTAssertEqual(store.menuTitle, "—")
        store.refresh(); await gate.waitForStart(); await gate.finish(.success(try snapshot(clock: clock))); await store.waitForRefresh()
        XCTAssertNil(store.error)
        clock.advance(3600)
        XCTAssertTrue(store.stale)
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
        let clock = Clock(); let gate = FetchGate(); let store = try store(gate, clock: clock)
        store.refresh(); await gate.waitForStart()
        await gate.finish(.success(try snapshot(clock: clock))); await store.waitForRefresh()
        clock.advance(331)
        XCTAssertNil(store.visibleSnapshot)
        XCTAssertEqual(store.menuTitle, "—")
        store.updateFreshness()
        XCTAssertNil(store.snapshot)
        XCTAssertTrue(store.error?.contains("expired") == true)
        XCTAssertNotNil(store.lastUsageAt)
        let calls = await gate.calls; XCTAssertEqual(calls, 1)
    }
    func testExpiryDuringOrdinaryRefreshRemovesPreviousData() async throws {
        let clock = Clock(); let gate = FetchGate(); let store = try store(gate, clock: clock)
        store.refresh(); await gate.waitForStart()
        await gate.finish(.success(try snapshot(clock: clock))); await store.waitForRefresh()
        store.refresh(); await gate.waitForStart()
        XCTAssertNotNil(store.visibleSnapshot)
        clock.advance(331); store.updateFreshness()
        XCTAssertNil(store.visibleSnapshot)
        XCTAssertEqual(store.menuTitle, "…")
        await gate.finish(.success(try snapshot(plan: "fresh", clock: clock))); await store.waitForRefresh()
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
        let clock = Clock(); let gate = FetchGate(); let store = try store(gate, clock: clock)
        for expected in [300.0, 600, 1200, 1800, 1800] {
            store.refresh(); await gate.waitForStart()
            await gate.finish(.failure(ClientError.timeout)); await store.waitForRefresh()
            XCTAssertEqual(store.nextRefreshDelay, expected)
            XCTAssertEqual(store.nextRefreshAt, clock.instant + .seconds(expected))
            store.refreshIfDue()
            XCTAssertFalse(store.refreshing)
        }
        // Explicit refresh bypasses a not-yet-due retry.
        store.refresh(); await gate.waitForStart()
        await gate.finish(.success(try snapshot(clock: clock))); await store.waitForRefresh()
        XCTAssertEqual(store.nextRefreshDelay, 300)
        XCTAssertNil(store.error)
        clock.advance(300)
        store.refreshIfDue(); await gate.waitForStart()
        for _ in 0..<20 { store.refreshIfDue() }
        let calls = await gate.calls; XCTAssertEqual(calls, 7)
        await gate.finish(.success(try snapshot(clock: clock))); await store.waitForRefresh()
        store.shutdown()
        XCTAssertNil(store.nextRefreshAt)
    }
    func testFreshnessTimerPublishesWithoutNetworkRefresh() async throws {
        let name = "CodexUsage.TimerTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(1, forKey: "refreshMinutes")
        let clock = Clock()
        clock.advance(-89.5)
        let value = try snapshot(clock: clock)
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
            let store = UsageStore(defaults: defaults, schedulingEnabled: false, now: { clock.date }, instant: { clock.instant },
                                   fetch: { throw ClientError.notFound })
            defer { store.shutdown() }
            let expected = saved.flatMap { [1, 5, 15, 30].contains($0) ? $0 : nil } ?? 5
            XCTAssertEqual(store.interval, expected)
            XCTAssertEqual(store.nextRefreshAt, clock.instant + .seconds(Double(expected * 60)))
            XCTAssertFalse(store.refreshing)
            XCTAssertNil(store.lastVerifiedAt)
        }
    }

    func testLaunchAutomaticAndManualCompletionKeepFiveMinuteCadenceAndPublish() async throws {
        let clock = Clock(); let gate = FetchGate(); let store = try store(gate, clock: clock)
        defer { store.shutdown() }
        // AppDelegate explicitly requests the first launch read, before the initial deadline.
        store.refresh(); await gate.waitForStart()
        clock.advance(20)
        await gate.finish(.success(try snapshot(used: 17, clock: clock)))
        await store.waitForRefresh()
        XCTAssertEqual(store.nextRefreshAt, clock.instant + .seconds(300))
        clock.advance(299)
        store.refreshIfDue()
        XCTAssertFalse(store.refreshing)
        clock.advance(1)
        store.refreshIfDue(); await gate.waitForStart()
        for _ in 0..<20 { store.refreshIfDue(); store.refresh() }
        var calls = await gate.calls; XCTAssertEqual(calls, 2)
        clock.advance(15)
        await gate.finish(.success(try snapshot(used: 31, clock: clock)))
        await store.waitForRefresh()
        XCTAssertEqual(store.visibleSnapshot?.usage.main?.primary?.remaining, 69)
        XCTAssertEqual(store.menuTitle, store.localizer.percent(69))
        XCTAssertEqual(store.lastVerifiedAt, clock.date)
        XCTAssertEqual(store.lastUsageAt, clock.date)
        XCTAssertEqual(store.nextRefreshAt, clock.instant + .seconds(300))
        store.refreshIfDue()
        XCTAssertFalse(store.refreshing)
        clock.advance(40)
        store.refresh(); await gate.waitForStart()
        clock.advance(10)
        await gate.finish(.success(try snapshot(used: 40, clock: clock)))
        await store.waitForRefresh()
        XCTAssertEqual(store.menuTitle, store.localizer.percent(60))
        XCTAssertEqual(store.nextRefreshAt, clock.instant + .seconds(300))
        calls = await gate.calls; XCTAssertEqual(calls, 3)
    }

    func testAutomaticBackoffRecoveryAndWakeDueGateForEverySupportedInterval() async throws {
        for interval in [1, 5, 15, 30] {
            let clock = Clock(); let gate = FetchGate(); let store = try store(gate, clock: clock)
            defer { store.shutdown() }
            store.interval = interval
            let base = Double(interval * 60)
            for failure in 1...6 {
                let due = try XCTUnwrap(store.nextRefreshAt)
                clock.date.addTimeInterval(failure.isMultiple(of: 2) ? 3600 : -3600)
                clock.advance(to: due - .seconds(1))
                // Wake observer and timer enter the same due gate.
                store.refreshIfDue()
                XCTAssertFalse(store.refreshing)
                clock.advance(to: due + .seconds(60)) // a wake after the deadline
                store.refreshIfDue(); await gate.waitForStart()
                for _ in 0..<10 { store.refreshIfDue() }
                let calls = await gate.calls; XCTAssertEqual(calls, failure)
                clock.advance(7)
                await gate.finish(.failure(ClientError.timeout)); await store.waitForRefresh()
                let delay = min(base * pow(2, Double(failure - 1)), 1800)
                XCTAssertEqual(store.nextRefreshDelay, delay)
                XCTAssertEqual(store.nextRefreshAt, clock.instant + .seconds(delay))
                XCTAssertNil(store.visibleSnapshot)
            }
            clock.advance(to: try XCTUnwrap(store.nextRefreshAt))
            store.refreshIfDue(); await gate.waitForStart()
            clock.advance(9)
            await gate.finish(.success(try snapshot(clock: clock))); await store.waitForRefresh()
            XCTAssertNil(store.error)
            XCTAssertEqual(store.nextRefreshDelay, base)
            XCTAssertEqual(store.nextRefreshAt, clock.instant + .seconds(base))
            let calls = await gate.calls; XCTAssertEqual(calls, 7)
        }
    }

    func testShorteningIntervalUsesElapsedTimeAndRefreshesOnceIfDue() async throws {
        for age in [290, 300, 330, 900] {
            let clock = Clock(), gate = FetchGate()
            let store = try store(gate, clock: clock)
            defer { store.shutdown() }
            store.interval = 15
            store.refresh()
            await gate.waitForStart()
            let completed = clock.instant
            await gate.finish(.success(try snapshot(clock: clock)))
            await store.waitForRefresh()
            clock.instant += .seconds(age) // Includes sleep, regardless of wall time.
            clock.date.addTimeInterval(-3600)
            store.interval = 5
            XCTAssertEqual(store.visibleSnapshot != nil, age < 330)
            XCTAssertEqual(store.refreshing, age >= 300, "Age \(age)")
            if age < 300 {
                XCTAssertEqual(store.nextRefreshAt, completed + .seconds(300))
                clock.advance(to: completed + .seconds(300))
                store.refreshIfDue()
            }
            guard store.refreshing else { XCTFail("No refresh at age \(age)"); continue }
            XCTAssertNil(store.nextRefreshAt)
            await gate.waitForStart()
            for _ in 0..<3 { store.refreshIfDue() }
            let calls = await gate.calls
            XCTAssertEqual(calls, 2)
            clock.advance(7)
            await gate.finish(.success(try snapshot(clock: clock)))
            await store.waitForRefresh()
            XCTAssertEqual(store.nextRefreshAt, clock.instant + .seconds(300))
        }
    }

    func testIntervalEditsKeepSeparateCompletionAndAcquisitionTimes() async throws {
        let clock = Clock(), gate = FetchGate()
        let store = try store(gate, clock: clock)
        defer { store.shutdown() }
        store.refresh()
        await gate.waitForStart()
        let reading = try snapshot(clock: clock)
        clock.advance(20)
        let completed = clock.instant
        await gate.finish(.success(reading))
        await store.waitForRefresh()
        clock.advance(250)
        store.interval = 15
        XCTAssertEqual(store.nextRefreshAt, completed + .seconds(900))
        clock.advance(40)
        store.interval = 5
        XCTAssertEqual(store.nextRefreshAt, completed + .seconds(300))
        XCTAssertNotNil(store.visibleSnapshot)
        clock.advance(20)
        store.interval = 15
        XCTAssertNil(store.snapshot, "The old five-minute reading expired before the edit")
        XCTAssertEqual(store.nextRefreshAt, completed + .seconds(900))
        XCTAssertFalse(store.refreshing)
    }

    func testIntervalEditsPreserveBackoffAndUseTheLatestCompletion() async throws {
        let clock = Clock(), gate = FetchGate()
        let store = try store(gate, clock: clock)
        defer { store.shutdown() }
        store.interval = 15
        for _ in 0..<2 {
            store.refresh()
            await gate.waitForStart()
            clock.advance(4)
            await gate.finish(.failure(ClientError.timeout))
            await store.waitForRefresh()
        }
        let failedAt = clock.instant
        clock.advance(350)
        store.interval = 5
        XCTAssertFalse(store.refreshing, "The second failure backs off to 600 seconds")
        XCTAssertEqual(store.nextRefreshAt, failedAt + .seconds(600))
        store.interval = 30
        XCTAssertEqual(store.nextRefreshAt, failedAt + .seconds(1800))
        store.interval = 1
        guard store.refreshing else { XCTFail("Already past the shortened backoff"); return }
        await gate.waitForStart()
        store.interval = 15
        clock.advance(1000)
        store.interval = 5
        store.refreshIfDue()
        XCTAssertNil(store.nextRefreshAt)
        let calls = await gate.calls
        XCTAssertEqual(calls, 3)
        await gate.finish(.failure(ClientError.timeout))
        await store.waitForRefresh()
        XCTAssertEqual(store.nextRefreshAt, clock.instant + .seconds(1200))
        store.refresh() // An explicit refresh can still bypass this delay.
        await gate.waitForStart()
        store.interval = 1
        clock.advance(3)
        await gate.finish(.success(try snapshot(clock: clock)))
        await store.waitForRefresh()
        XCTAssertEqual(store.nextRefreshAt, clock.instant + .seconds(60))
        XCTAssertNil(store.error)
        store.shutdown()
        clock.advance(61)
        store.interval = 5
        store.refreshIfDue()
        XCTAssertFalse(store.refreshing)
        XCTAssertNil(store.nextRefreshAt)
        let finalCalls = await gate.calls
        XCTAssertEqual(finalCalls, 4)
    }

    func testEditedIntervalArmsRemainingTimeAndCoalescesQueuedCallbacks() async throws {
        let name = "CodexUsage.IntervalTimer." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let clock = Clock(), gate = FetchGate()
        let store = UsageStore(defaults: defaults, now: { clock.date }, instant: { clock.instant },
                               fetch: { try await gate.fetch() })
        defer { store.shutdown() }
        func timer(_ key: String) throws -> Timer {
            try XCTUnwrap(Mirror(reflecting: store).children.first { $0.label == key }?.value as? Timer)
        }
        store.interval = 15
        store.refresh()
        await gate.waitForStart()
        await gate.finish(.success(try snapshot(clock: clock)))
        await store.waitForRefresh()
        let oldPoll = try timer("timer")
        clock.advance(290)
        clock.date.addTimeInterval(3600)
        store.interval = 5
        XCTAssertFalse(oldPoll.isValid)
        XCTAssertEqual(try timer("timer").fireDate.timeIntervalSinceNow, 10, accuracy: 1)
        XCTAssertEqual(try timer("freshnessTimer").fireDate.timeIntervalSinceNow, 40, accuracy: 1)
        store.interval = 15
        clock.advance(40)
        try timer("timer").fire()
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.post(name: .NSSystemClockDidChange, object: nil)
        store.interval = 5
        XCTAssertNil(store.snapshot)
        XCTAssertTrue(store.refreshing)
        XCTAssertNil(store.nextRefreshAt)
        guard store.refreshing else { return }
        await gate.waitForStart()
        for _ in 0..<100 {
            let trace = store.refreshDiagnostics
            if trace.contains("timer ignored: superseded") && trace.contains("wake ") && trace.contains("clockChange ") { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let trace = store.refreshDiagnostics
        XCTAssertTrue(trace.contains("timer ignored: superseded"))
        XCTAssertTrue(trace.contains("wake not-due"))
        XCTAssertTrue(trace.contains("clockChange not-due"))
        let calls = await gate.calls
        XCTAssertEqual(calls, 2)
        clock.advance(8)
        await gate.finish(.success(try snapshot(clock: clock)))
        await store.waitForRefresh()
        XCTAssertEqual(store.nextRefreshAt, clock.instant + .seconds(300))
        XCTAssertTrue(try timer("timer").isValid)
    }

    func testCancelledAutomaticReadAndInFlightIntervalChangeRearmAfterCleanup() async throws {
        let clock = Clock(); let gate = FetchGate(); let store = try store(gate, clock: clock)
        defer { store.shutdown() }
        clock.advance(to: try XCTUnwrap(store.nextRefreshAt))
        store.refreshIfDue(); await gate.waitForStart()
        store.interval = 15
        store.cancelRefresh()
        clock.advance(1000)
        for _ in 0..<20 { store.refreshIfDue(); store.refresh() }
        XCTAssertTrue(store.refreshing)
        var calls = await gate.calls; XCTAssertEqual(calls, 1)
        await gate.finish(.success(try snapshot(plan: "cancelled", clock: clock)))
        await store.waitForRefresh()
        XCTAssertNil(store.snapshot)
        XCTAssertNil(store.lastVerifiedAt)
        XCTAssertNil(store.error)
        XCTAssertFalse(store.refreshing)
        XCTAssertEqual(store.nextRefreshAt, clock.instant + .seconds(900))
        clock.advance(to: try XCTUnwrap(store.nextRefreshAt))
        store.refreshIfDue(); await gate.waitForStart()
        await gate.finish(.success(try snapshot(plan: "accepted", clock: clock)))
        await store.waitForRefresh()
        XCTAssertEqual(store.visibleSnapshot?.plan, "accepted")
        XCTAssertEqual(store.nextRefreshAt, clock.instant + .seconds(900))
        calls = await gate.calls; XCTAssertEqual(calls, 2)
    }

    func testThirtySecondLocalTicksExpireDataWithoutFetchingOrRescheduling() async throws {
        let clock = Clock(); let gate = FetchGate(); let store = try store(gate, clock: clock)
        defer { store.shutdown() }
        store.refresh(); await gate.waitForStart()
        await gate.finish(.success(try snapshot(clock: clock))); await store.waitForRefresh()
        let deadline = store.nextRefreshAt
        for tick in 1...11 {
            clock.advance(30)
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
        let store = UsageStore(defaults: defaults, now: { clock.date }, instant: { clock.instant }, fetch: { try await gate.fetch() })
        defer { store.shutdown() }
        func timer() -> Timer? { Mirror(reflecting: store).children.first { $0.label == "timer" }?.value as? Timer }
        let original = try XCTUnwrap(timer())
        original.fire() // Its MainActor task is queued behind this synchronous interval change.
        store.interval = 15
        let replacement = try XCTUnwrap(timer())
        // Make even the new deadline due before the obsolete callback runs.
        clock.advance(900)
        for _ in 0..<100 {
            if store.refreshDiagnostics.contains("timer ignored: superseded") { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(store.refreshDiagnostics.contains("timer ignored: superseded"))
        XCTAssertTrue(timer() === replacement)
        XCTAssertTrue(replacement.isValid)
        XCTAssertFalse(original.isValid)
        XCTAssertEqual(store.nextRefreshAt, clock.instant)
        replacement.fire()
        store.shutdown()
        let stopped = store.refreshDiagnostics
        await Task.yield()
        XCTAssertEqual(store.refreshDiagnostics, stopped)
        XCTAssertFalse(try XCTUnwrap(timer()).isValid)
        XCTAssertNil(store.nextRefreshAt)
        XCTAssertFalse(store.refreshing)
        let calls = await gate.calls
        XCTAssertEqual(calls, 0)
    }

    func testRollbackBeforePublicationDoesNotExtendExpiry() async throws {
        let name = "CodexUsage.DelayedPublication." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let clock = Clock(), gate = FetchGate()
        let store = UsageStore(defaults: defaults, now: { clock.date }, instant: { clock.instant }, fetch: { try await gate.fetch() })
        defer { store.shutdown() }
        store.refresh()
        await gate.waitForStart()
        let accepted = try snapshot(clock: clock)
        clock.date.addTimeInterval(-3600)
        await gate.finish(.success(accepted))
        await store.waitForRefresh()
        func timer(_ key: String) throws -> Timer {
            let value = Mirror(reflecting: store).children.first { $0.label == key }?.value
            return try XCTUnwrap(value as? Timer)
        }
        XCTAssertEqual(try timer("freshnessTimer").fireDate.timeIntervalSinceNow, 330, accuracy: 1)
        XCTAssertEqual(try timer("timer").fireDate.timeIntervalSinceNow, 300, accuracy: 1)
        // A superseded early expiry must not rearm over the new interval's timer.
        try timer("freshnessTimer").fire()
        store.interval = 15
        let replacement = try timer("freshnessTimer")
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertTrue(try timer("freshnessTimer") === replacement)
        XCTAssertEqual(replacement.fireDate.timeIntervalSinceNow, 930, accuracy: 1)
        XCTAssertEqual(store.visibleSnapshot?.fetchedAt, accepted.fetchedAt)
    }

    func testWallJumpsAloneDoNotExpireOrAdmit() async throws {
        let clock = Clock(), gate = FetchGate()
        let store = try store(gate, clock: clock)
        defer { store.shutdown() }
        store.refresh()
        await gate.waitForStart()
        let accepted = try snapshot(clock: clock)
        await gate.finish(.success(accepted))
        await store.waitForRefresh()
        let deadline = store.nextRefreshAt
        for jump in [-3600, -90, 7200] {
            clock.date = accepted.fetchedAt.addingTimeInterval(Double(jump))
            store.refreshIfDue()
            XCTAssertEqual(store.visibleSnapshot?.fetchedAt, accepted.fetchedAt)
            XCTAssertEqual(store.lastUsageAt, accepted.fetchedAt)
            XCTAssertEqual(store.nextRefreshAt, deadline)
            let projected = clock.date.addingTimeInterval(300)
                .formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .colon))
            let trace = store.refreshDiagnostics.split(separator: "\n")
            XCTAssertTrue(trace.first?.contains("next=\(projected)") == true)
            XCTAssertTrue(trace.last?.contains("deltaMs=-300000.0; deadline=\(projected)") == true)
            XCTAssertFalse(store.refreshing)
            if store.refreshing {
                await gate.waitForStart()
                await gate.finish(.failure(ClientError.timeout))
                await store.waitForRefresh()
                return
            }
        }
    }

    func testElapsedPollAndExpiryUseDifferentAnchorsAcrossClockJumps() async throws {
        for (jump, handoff) in [(-3600, 0), (-90, 20), (3600, 20)] {
            let clock = Clock(), gate = FetchGate()
            let store = try store(gate, clock: clock)
            defer { store.shutdown() }
            store.refresh()
            await gate.waitForStart()
            let result = try snapshot(clock: clock)
            clock.advance(Double(handoff))
            clock.date.addTimeInterval(Double(jump))
            await gate.finish(.success(result))
            await store.waitForRefresh()
            let poll = result.acquiredAt + .seconds(300 + handoff)
            XCTAssertEqual(store.nextRefreshAt, poll)
            clock.advance(to: poll - .milliseconds(1))
            store.refreshIfDue()
            XCTAssertFalse(store.refreshing)
            XCTAssertNotNil(store.visibleSnapshot)
            clock.advance(to: poll)
            store.refreshIfDue()
            guard store.refreshing else { return XCTFail("Elapsed polling deadline was missed") }
            await gate.waitForStart()
            XCTAssertNil(store.nextRefreshAt)
            XCTAssertTrue(store.refreshDiagnostics.contains("next=none"))
            clock.advance(to: result.acquiredAt + .seconds(330) - .milliseconds(1))
            XCTAssertNotNil(store.visibleSnapshot)
            clock.advance(to: result.acquiredAt + .seconds(330))
            XCTAssertNil(store.visibleSnapshot)
            store.updateFreshness()
            XCTAssertNil(store.snapshot)
            clock.date.addTimeInterval(-7200)
            XCTAssertNil(store.visibleSnapshot)
            XCTAssertEqual(store.lastUsageAt, result.fetchedAt)
            await gate.finish(.failure(ClientError.timeout))
            await store.waitForRefresh()
            XCTAssertEqual(store.nextRefreshAt, clock.instant + .seconds(300))
            let calls = await gate.calls
            XCTAssertEqual(calls, 2)
        }
    }

    func testExpiredHandoffNeverPublishesAndIntervalCannotReviveIt() async throws {
        let clock = Clock(), gate = FetchGate()
        let store = try store(gate, clock: clock)
        defer { store.shutdown() }
        var published = 0
        let observation = store.$snapshot.sink { if $0 != nil { published += 1 } }
        defer { observation.cancel() }
        store.refresh()
        await gate.waitForStart()
        let result = try snapshot(clock: clock)
        clock.instant += .seconds(330)
        await gate.finish(.success(result))
        await store.waitForRefresh()
        XCTAssertEqual(published, 0)
        XCTAssertNil(store.snapshot)
        XCTAssertTrue(store.stale)
        XCTAssertEqual(store.lastVerifiedAt, result.fetchedAt)
        XCTAssertEqual(store.nextRefreshAt, clock.instant + .seconds(300))

        store.refresh()
        await gate.waitForStart()
        await gate.finish(.success(try snapshot(clock: clock)))
        await store.waitForRefresh()
        XCTAssertEqual(published, 1)
        clock.advance(90)
        store.interval = 1
        XCTAssertNil(store.snapshot, "A shorter interval rechecks the original age")
        store.refresh()
        await gate.waitForStart()
        await gate.finish(.success(try snapshot(clock: clock)))
        await store.waitForRefresh()
        clock.advance(90)
        XCTAssertNil(store.visibleSnapshot)
        store.interval = 15
        XCTAssertNil(store.snapshot, "A longer interval cannot revive an expired, unprocessed reading")
        XCTAssertEqual(store.nextRefreshAt, clock.instant + .seconds(810))
    }

    func testClockRollbackRearmsOriginalDeadlineAndLateWakeCoalesces() async throws {
        let name = "CodexUsage.ClockChange." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let clock = Clock(), gate = FetchGate()
        let started = expectation(description: "one late automatic read")
        let store = UsageStore(defaults: defaults, now: { clock.date }, instant: { clock.instant },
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
        XCTAssertEqual(replacement.fireDate.timeIntervalSinceNow, 300, accuracy: 1)
        var calls = await gate.calls
        XCTAssertEqual(calls, 0)
        // A late native callback and the real process-local wake observer share one gate.
        clock.advance(to: deadline + .seconds(3600))
        replacement.fire()
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        await fulfillment(of: [started], timeout: 3)
        guard store.refreshing else { XCTFail("Due callbacks did not start retrieval"); return }
        for _ in 0..<100 {
            let trace = store.refreshDiagnostics
            if trace.contains("wake ") && (trace.contains("timer due;") || trace.contains("timer ignored: superseded")) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let trace = store.refreshDiagnostics
        XCTAssertTrue(trace.contains("timer due;") || trace.contains("timer ignored: superseded"))
        XCTAssertTrue(trace.contains("wake due;") || trace.contains("wake not-due; deltaMs=none"))
        XCTAssertNotEqual(trace.contains("timer admitted"), trace.contains("wake admitted"))
        for _ in 0..<20 { store.refreshIfDue(); store.refresh() }
        clock.advance(10)
        await gate.finish(.success(try snapshot(clock: clock)))
        await store.waitForRefresh()
        calls = await gate.calls
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(store.nextRefreshAt, clock.instant + .seconds(300))
        XCTAssertTrue(try XCTUnwrap(timer()).isValid)
        XCTAssertFalse(replacement.isValid)
        XCTAssertNotNil(store.visibleSnapshot)
    }

    func testClockChangeAndEarlyWakeRearmBothTimersForTimeLeft() async throws {
        let name = "CodexUsage.Resync." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let clock = Clock(), gate = FetchGate()
        let store = UsageStore(defaults: defaults, now: { clock.date }, instant: { clock.instant },
                               fetch: { try await gate.fetch() })
        defer { store.shutdown() }
        func timer(_ key: String) throws -> Timer {
            try XCTUnwrap(Mirror(reflecting: store).children.first { $0.label == key }?.value as? Timer)
        }
        func waitForTrace(_ message: String) async throws {
            for _ in 0..<100 {
                if store.refreshDiagnostics.contains(message) { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTFail("Missing callback \(message)")
        }
        store.refresh()
        await gate.waitForStart()
        let result = try snapshot(clock: clock)
        await gate.finish(.success(result))
        await store.waitForRefresh()
        let poll = store.nextRefreshAt
        let original = try timer("freshnessTimer")
        clock.advance(120)
        clock.date.addTimeInterval(-90)
        NotificationCenter.default.post(name: .NSSystemClockDidChange, object: nil)
        try await waitForTrace("clockChange not-due; deltaMs=-180000.0")
        XCTAssertFalse(original.isValid)
        XCTAssertEqual(try timer("timer").fireDate.timeIntervalSinceNow, 180, accuracy: 1)
        XCTAssertEqual(try timer("freshnessTimer").fireDate.timeIntervalSinceNow, 210, accuracy: 1)
        clock.advance(100) // Time passes while the run loop is suspended.
        clock.date.addTimeInterval(3600)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await waitForTrace("wake not-due; deltaMs=-80000.0")
        XCTAssertEqual(store.nextRefreshAt, poll)
        XCTAssertEqual(try timer("timer").fireDate.timeIntervalSinceNow, 80, accuracy: 1)
        XCTAssertEqual(try timer("freshnessTimer").fireDate.timeIntervalSinceNow, 110, accuracy: 1)
        XCTAssertEqual(store.visibleSnapshot?.fetchedAt, result.fetchedAt)
        let calls = await gate.calls
        XCTAssertEqual(calls, 1)

        store.refresh()
        await gate.waitForStart()
        clock.advance(100)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await waitForTrace("wake not-due; deltaMs=none")
        XCTAssertEqual(try timer("freshnessTimer").fireDate.timeIntervalSinceNow, 10, accuracy: 1)
        XCTAssertFalse(try timer("timer").isValid)
        clock.advance(10)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        for _ in 0..<100 where store.snapshot != nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(store.snapshot)
        XCTAssertTrue(store.refreshing)
        await gate.finish(.success(try snapshot(clock: clock)))
        await store.waitForRefresh()
        XCTAssertNotNil(store.visibleSnapshot)
        XCTAssertEqual(store.nextRefreshAt, clock.instant + .seconds(300))
        let finalCalls = await gate.calls
        XCTAssertEqual(finalCalls, 2)
    }

    func testEarlyFreshnessOneShotRearmsOriginalExpiryWithoutFetching() async throws {
        let name = "CodexUsage.EarlyExpiryTimer." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let clock = Clock(), gate = FetchGate()
        let store = UsageStore(defaults: defaults, now: { clock.date }, instant: { clock.instant }, fetch: { try await gate.fetch() })
        defer { store.shutdown() }
        store.refresh(); await gate.waitForStart()
        let accepted = try snapshot(clock: clock)
        await gate.finish(.success(accepted)); await store.waitForRefresh()
        func timer(_ name: String) -> Timer? {
            Mirror(reflecting: store).children.first { $0.label == name }?.value as? Timer
        }
        let automatic = try XCTUnwrap(timer("timer"))
        let automaticDeadline = store.nextRefreshAt
        let original = try XCTUnwrap(timer("freshnessTimer"))
        let expiry = accepted.acquiredAt + .seconds(330)
        clock.advance(to: expiry - .milliseconds(250))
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
        clock.advance(to: expiry)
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
        let store = UsageStore(defaults: defaults, now: { clock.date }, instant: { clock.instant }, fetch: {
            try await gate.fetch(onStart: { started.fulfill() })
        })
        defer { store.shutdown() }
        func timer() -> Timer? {
            Mirror(reflecting: store).children.first { $0.label == "timer" }?.value as? Timer
        }
        let original = try XCTUnwrap(timer())
        let deadline = try XCTUnwrap(store.nextRefreshAt)
        clock.advance(to: deadline - .microseconds(343))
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
        clock.advance(to: deadline)
        replacement.fireDate = Date().addingTimeInterval(0.02)
        await fulfillment(of: [started], timeout: 3)
        let calls = await gate.calls
        guard calls == 1 else {
            XCTFail("Due callback must start exactly one read; got \(calls)")
            return
        }
        await gate.finish(.success(try snapshot(clock: clock)))
        await store.waitForRefresh()
        XCTAssertEqual(store.lastVerifiedAt, clock.date)
        XCTAssertEqual(store.nextRefreshAt, deadline + .seconds(300))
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
        let store = UsageStore(defaults: defaults, now: { clock.date }, instant: { clock.instant }, fetch: {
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
        clock.advance(to: try XCTUnwrap(deadline))
        original.fireDate = Date().addingTimeInterval(0.02)
        await fulfillment(of: [first], timeout: 3)
        let firstCalls = await gate.calls
        guard firstCalls == 1 else {
            XCTFail("First automatic callback must start exactly one fetch; got \(firstCalls)")
            return
        }
        await gate.waitForStart()
        XCTAssertFalse(original.isValid)
        clock.advance(12)
        await gate.finish(.success(try snapshot(used: 23, clock: clock)))
        await store.waitForRefresh()
        XCTAssertEqual(store.lastVerifiedAt, clock.date)
        XCTAssertEqual(store.visibleSnapshot?.usage.main?.primary?.remaining, 77)
        XCTAssertEqual(store.menuTitle, store.localizer.percent(77))
        XCTAssertEqual(store.nextRefreshAt, clock.instant + .seconds(300))
        let rearmed = try timer()
        XCTAssertFalse(rearmed === original)
        XCTAssertTrue(rearmed.isValid)
        XCTAssertEqual(rearmed.fireDate.timeIntervalSinceNow, 300, accuracy: 1)
        clock.advance(to: try XCTUnwrap(store.nextRefreshAt))
        rearmed.fireDate = Date().addingTimeInterval(0.02)
        await fulfillment(of: [second], timeout: 3)
        let secondCalls = await gate.calls
        guard secondCalls == 2 else {
            XCTFail("Rearmed automatic callback must start exactly one more fetch; got \(secondCalls)")
            return
        }
        await gate.waitForStart()
        await gate.finish(.success(try snapshot(used: 32, clock: clock)))
        await store.waitForRefresh()
        XCTAssertEqual(store.visibleSnapshot?.usage.main?.primary?.remaining, 68)
        XCTAssertTrue(try timer().isValid)
        XCTAssertEqual(store.nextRefreshAt, clock.instant + .seconds(300))
    }
}
