import XCTest
@testable import CodexCore

final class SnapshotReaderTests: XCTestCase {
    let original = Data(#"{"account":{"type":"chatgpt","planType":"prolite","email":"first@example.invalid"}}"#.utf8)
    let usage = Data(#"{"rateLimits":{"planType":"prolite","primary":{"usedPercent":40}}}"#.utf8)
    func read(before: Data? = nil, usageData: Data? = nil, after: Data? = nil) throws -> Snapshot {
        var ids = [Int]()
        let result = try SnapshotReader.read(executable: "/test/codex", version: "codex-cli test") { id, method, params in
            ids.append(id)
            if id == 3 { XCTAssertEqual(method, "account/rateLimits/read"); return usageData ?? self.usage }
            XCTAssertEqual(method, "account/read")
            XCTAssertEqual(params["refreshToken"] as? Bool, false)
            return id == 2 ? before ?? self.original : after ?? self.original
        }
        XCTAssertEqual(ids, [2, 3, 4])
        return result
    }
    func testCoherentUnknownPlanAndOrderedReadback() throws {
        let snapshot = try read()
        XCTAssertEqual(snapshot.plan, "prolite")
        XCTAssertEqual(snapshot.usage.main?.primary?.remaining, 60)
    }
    func testCoherentNoWindowsAndResetOnlyResponsesAreNotErrors() throws {
        for payload in [#"{"rateLimits":null}"#, #"{"rateLimitResetCredits":{"availableCount":3}}"#] {
            let snapshot = try read(usageData: Data(payload.utf8))
            XCTAssertFalse(snapshot.usage.hasKnownUsage)
            XCTAssertTrue(snapshot.usage.buckets.isEmpty)
        }
    }
    func testSamePlanDifferentAccountRejected() {
        let changed = Data(#"{"account":{"type":"chatgpt","planType":"prolite","email":"second@example.invalid"}}"#.utf8)
        XCTAssertThrowsError(try read(after: changed)) { XCTAssertEqual(($0 as? ClientError)?.localizedDescription, ClientError.accountChanged.localizedDescription) }
    }
    private func account(userID: Any?, email: Any = NSNull()) throws -> Data {
        let fields: [String: Any] = ["type": "chatgpt", "planType": "prolite", "email": email]
        var result: [String: Any] = ["account": fields, "requiresOpenaiAuth": true]
        result["userId"] = userID
        return try JSONSerialization.data(withJSONObject: result)
    }
    private func assertAccountChanged(_ before: Data, _ after: Data, line: UInt = #line) {
        XCTAssertThrowsError(try read(before: before, after: after), line: line) {
            guard case .accountChanged? = $0 as? ClientError else { return XCTFail("Expected accountChanged", line: line) }
        }
    }
    func testUserIDMustMatchWithNullOrUnchangedEmail() throws {
        for email: Any in [NSNull(), "same@example.invalid"] {
            let first = try account(userID: "fixture-A", email: email)
            XCTAssertEqual(try read(before: first, after: first).usage.main?.primary?.remaining, 60)
            assertAccountChanged(first, try account(userID: "fixture-B", email: email))
        }
        assertAccountChanged(try account(userID: "same"), try account(userID: "same", email: "other@example.invalid"))
    }
    func testUserIDIsOpaqueAndIndependentOfUsageAccountID() throws {
        let first = try account(userID: "fixture-A")
        let after = Data(#"{"userId":"fixture-\u0041","account":{"type":"chatgpt","planType":"prolite","email":null,"userId":"ignored"},"future":1}"#.utf8)
        let limits = Data(#"{"accountId":"other-workspace","rateLimits":{"primary":{"usedPercent":25}}}"#.utf8)
        XCTAssertEqual(try read(before: first, usageData: limits, after: after).usage.main?.primary?.remaining, 75)
        assertAccountChanged(first, try account(userID: "fixture-a"))
        assertAccountChanged(first, try account(userID: "fixture-A "))
        assertAccountChanged(try account(userID: "\u{E9}"), try account(userID: "e\u{301}"))
    }
    func testUserIDLegacyFallbackRequiresBothUnavailable() throws {
        let known = try account(userID: "fixture-A")
        let unavailable = try [account(userID: nil), account(userID: NSNull())]
        for first in unavailable {
            for last in unavailable {
                XCTAssertEqual(try read(before: first, after: last).plan, "prolite")
            }
            assertAccountChanged(known, first)
            assertAccountChanged(first, known)
        }
    }
    func testMalformedUserIDOnEitherReadFailsClosed() throws {
        let valid = try account(userID: "fixture-A")
        let invalid: [Any] = ["", " \t\r\n", "\u{00A0}\u{2003}", 17, false, ["fixture-A"], ["id": "fixture-A"]]
        for value in invalid {
            let bad = try account(userID: value)
            for (first, last) in [(bad, valid), (valid, bad), (bad, bad)] {
                XCTAssertThrowsError(try read(before: first, after: last)) {
                    guard case .malformed? = $0 as? ClientError else { return XCTFail("Expected malformed") }
                }
            }
        }
    }
    func testSignOutDuringUsageRejected() { XCTAssertThrowsError(try read(after: Data(#"{"account":null}"#.utf8))) }
    func testMismatchedUsagePlanRejected() {
        XCTAssertThrowsError(try read(usageData: Data(#"{"rateLimits":{"planType":"other"}}"#.utf8)))
    }
    func testAbsentEmailAndOptionalUsagePlanStillWork() throws {
        let anonymous = Data(#"{"account":{"type":"chatgpt","planType":"future"}}"#.utf8)
        let limits = Data(#"{"rateLimits":{"secondary":{"usedPercent":3}}}"#.utf8)
        XCTAssertEqual(try read(before: anonymous, usageData: limits, after: anonymous).plan, "future")
    }
    func testSupportedAndSyntheticFuturePlansPreserveRawIdentityAndQuota() throws {
        // From installed 0.159.2 PlanType; future_a/b are hypothetical, not observed identifiers.
        let plans = ["free", "go", "plus", "pro", "prolite", "promax", "team",
                     "self_serve_business_prolite", "self_serve_business_usage_based", "business", "ent26",
                     "enterprise_cbp_automation", "enterprise_cbp_usage_based", "enterprise",
                     "edu", "edu_plus", "edu_pro", "unknown", "synthetic_future_a", "synthetic_future_b"]
        for plan in plans {
            let account = Data("{\"account\":{\"type\":\"chatgpt\",\"planType\":\"\(plan)\"}}".utf8)
            let limits = Data("{\"rateLimits\":{\"planType\":\"\(plan)\",\"secondary\":{\"usedPercent\":17,\"windowDurationMins\":77},\"future\":true}}".utf8)
            let snapshot = try read(before: account, usageData: limits, after: account)
            XCTAssertEqual(snapshot.account.planType, plan)
            XCTAssertEqual(snapshot.usage.main?.planType, plan)
            XCTAssertEqual(snapshot.plan, plan)
            XCTAssertEqual(snapshot.usage.main?.windows.count, 1)
            XCTAssertEqual(snapshot.usage.main?.windows.first?.remaining, 83)
        }
    }
    func testUnknownOrSimilarlyDisplayedPlansDoNotCollapseConsistencyChecks() {
        for (opening, closing) in [("synthetic_future_a", "synthetic_future_b"), ("pro", "prolite")] {
            func account(_ plan: String) -> Data {
                Data("{\"account\":{\"type\":\"chatgpt\",\"planType\":\"\(plan)\"}}".utf8)
            }
            let limits = Data("{\"rateLimits\":{\"planType\":\"\(opening)\",\"primary\":{\"usedPercent\":40}}}".utf8)
            XCTAssertThrowsError(try read(before: account(opening), usageData: limits, after: account(closing))) {
                guard case .accountChanged? = $0 as? ClientError else { return XCTFail("Expected accountChanged") }
            }
            XCTAssertThrowsError(try read(before: account(closing), usageData: limits, after: account(closing))) {
                guard case .accountChanged? = $0 as? ClientError else { return XCTFail("Expected accountChanged") }
            }
        }
    }
    func testJSONKeyOrderDoesNotChangeIdentity() throws {
        let reordered = Data(#"{"account":{"email":"first@example.invalid","planType":"prolite","type":"chatgpt"}}"#.utf8)
        XCTAssertEqual(try read(after: reordered).plan, "prolite")
    }
    func testChangingUnknownFieldsDoesNotRejectAnOtherwiseCoherentRead() throws {
        let extended = Data(#"{"account":{"type":"chatgpt","planType":"prolite","email":"first@example.invalid","futureTimestamp":123}}"#.utf8)
        XCTAssertEqual(try read(after: extended).plan, "prolite")
    }
    func testMalformedFinalReadNeverPublishes() { XCTAssertThrowsError(try read(after: Data("broken".utf8))) }
    func testAccountNotificationAbortsRefresh() {
        XCTAssertThrowsError(try RPC.response(Data(#"{"method":"account/updated","params":{"planType":"prolite"}}"#.utf8), id: 3))
    }
    func testStartupNotificationDiscardsOpeningReadAndUsesNewIDs() throws {
        var generation: UInt64 = 0
        var ids = [Int]()
        let snapshot = try SnapshotReader.read(executable: "/test", version: "test", generation: { generation }) { id, method, _ in
            ids.append(id)
            if id == 2 {
                generation += 1
                // Even an invalidated sign-out response cannot establish state.
                return Data(#"{"account":null}"#.utf8)
            }
            return method == "account/read" ? self.original : self.usage
        }
        XCTAssertEqual(ids, [2, 3, 4, 5])
        XCTAssertEqual(snapshot.usage.main?.primary?.remaining, 60)
    }
    func testNotificationDuringUsageDiscardsCandidateEvenWhenAccountReturnsToA() throws {
        var generation: UInt64 = 0
        var ids = [Int]()
        let result = try SnapshotReader.read(executable: "/test", version: "test", generation: { generation }) { id, method, _ in
            ids.append(id)
            if id == 3 {
                generation += 2 // Observable A -> B -> A, same closing metadata.
                return Data(#"{"rateLimits":{"primary":{"usedPercent":99}}}"#.utf8)
            }
            return method == "account/read" ? self.original : self.usage
        }
        XCTAssertEqual(ids, [2, 3, 4, 5, 6])
        XCTAssertEqual(result.usage.main?.primary?.remaining, 60)
    }
    func testPendingNotificationAfterClosingReplyInvalidatesAttempt() throws {
        var generation: UInt64 = 0
        var finishes = 0
        var calls = 0
        var finalDrain = ContinuousClock.now
        let result = try SnapshotReader.read(executable: "/test", version: "test", generation: { generation }, finishRead: {
            finalDrain = .now
            finishes += 1
            if finishes == 1 { generation += 1 }
        }) { _, method, _ in
            calls += 1
            return method == "account/read" ? self.original : self.usage
        }
        XCTAssertEqual(finishes, 2)
        XCTAssertEqual(calls, 6)
        XCTAssertGreaterThanOrEqual(result.acquiredAt, finalDrain)
        XCTAssertLessThanOrEqual(result.acquiredAt, .now)
    }
    func testRepeatedInvalidationFailsClosedAfterThreeAttempts() {
        var generation: UInt64 = 0
        var calls = 0
        XCTAssertThrowsError(try SnapshotReader.read(executable: "/test", version: "test", generation: { generation }) { _, _, _ in
            calls += 1
            generation += 1
            return self.original
        }) { XCTAssertEqual(($0 as? ClientError)?.localizedDescription, ClientError.accountChanged.localizedDescription) }
        XCTAssertEqual(calls, 3)
    }
    func testStableSignOutAndUnsupportedAuthFailWithoutUsageRead() {
        for payload in [#"{"account":null}"#, #"{"account":{"type":"apiKey"}}"#] {
            var calls = 0
            XCTAssertThrowsError(try SnapshotReader.read(executable: "/test", version: "test") { _, method, _ in
                calls += 1
                XCTAssertEqual(method, "account/read")
                return Data(payload.utf8)
            })
            XCTAssertEqual(calls, 1)
        }
    }
    func testCancellationAndTimeoutAreNotRetried() {
        for error: any Error in [CancellationError(), ClientError.timeout] {
            var calls = 0
            XCTAssertThrowsError(try SnapshotReader.read(executable: "/test", version: "test") { _, _, _ in
                calls += 1
                throw error
            })
            XCTAssertEqual(calls, 1)
        }
    }
    func testLocaleAwarePercent() {
        XCTAssertEqual(UsageFormatting.percent(83, locale: Locale(identifier: "en_US")), "83%")
        XCTAssertTrue(UsageFormatting.percent(83, locale: Locale(identifier: "de_DE")).contains("83"))
    }
}
