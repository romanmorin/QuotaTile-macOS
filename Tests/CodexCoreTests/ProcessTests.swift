import XCTest
@testable import CodexCore

final class ProcessTests: XCTestCase {
    func testFragmentedResponseAndNotification() throws {
        let script = "read request; printf '%s\\n' '{\"method\":\"notice\"}'; printf '%s' '{\"id\":1,'; sleep 0.05; printf '%s\\n' '\"result\":{\"ok\":true}}'"
        let process = try StdioProcess(url: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], timeout: 2)
        defer { process.close() }
        let result = try process.request(id: 1, method: "initialize", params: [:])
        XCTAssertEqual(try JSONSerialization.jsonObject(with: result) as? [String: Bool], ["ok": true])
    }
    func testUnexpectedExit() throws {
        let process = try StdioProcess(url: URL(fileURLWithPath: "/usr/bin/true"), arguments: [], timeout: 1)
        defer { process.close() }
        XCTAssertThrowsError(try process.line()) { XCTAssertEqual(($0 as? ClientError)?.localizedDescription, ClientError.terminated.localizedDescription) }
    }
    func testTimeoutAndCleanupWhenTermIgnored() throws {
        let start = Date()
        let process = try StdioProcess(url: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "trap '' TERM; while :; do :; done"], timeout: 0.15)
        XCTAssertThrowsError(try process.line()) { XCTAssertEqual(($0 as? ClientError)?.localizedDescription, ClientError.timeout.localizedDescription) }
        process.close()
        process.close()
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }
    func testBoundedOutput() throws {
        let process = try StdioProcess(url: URL(fileURLWithPath: "/usr/bin/head"), arguments: ["-c", "2100000", "/dev/zero"], timeout: 3)
        defer { process.close() }
        XCTAssertThrowsError(try process.line()) { XCTAssertEqual(($0 as? ClientError)?.localizedDescription, ClientError.malformed.localizedDescription) }
    }
    func testLineLimitIncludesNewlineAndLeavesNextLineIntact() throws {
        let limit = 2 * 1024 * 1024
        let script = "/usr/bin/head -c \(limit - 1) /dev/zero; printf '\\nnext\\n'; /usr/bin/head -c \(limit) /dev/zero; printf '\\n'"
        let process = try StdioProcess(url: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script])
        defer { process.close() }
        XCTAssertTrue(try process.line() == Data(repeating: 0, count: limit - 1))
        XCTAssertEqual(try process.line(), Data("next".utf8))
        XCTAssertThrowsError(try process.line()) {
            guard case ClientError.malformed = $0 else { return XCTFail("Expected malformed") }
        }
    }
    func testBufferedLinesAndSplitTailKeepTheirBoundaries() throws {
        let script = #"printf 'first\nsecond\npart'; read request; printf 'ial\n\nlast\n'"#
        let process = try StdioProcess(url: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], timeout: 2)
        defer { process.close() }
        XCTAssertEqual(try process.line(), Data("first".utf8))
        XCTAssertEqual(try process.line(), Data("second".utf8))
        try process.send([:])
        XCTAssertEqual(try process.line(), Data("partial".utf8))
        XCTAssertTrue(try process.line().isEmpty)
        XCTAssertEqual(try process.line(), Data("last".utf8))
    }
    func testMalformedProcessResponse() throws {
        let process = try StdioProcess(url: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "read request; printf 'invalid\\n'"], timeout: 1)
        defer { process.close() }
        XCTAssertThrowsError(try process.request(id: 1, method: "initialize", params: [:]))
    }
    func testAccountNotificationGenerationAndLateResponseCorrelation() throws {
        let script = "read request; printf '%s\\n' '{\"method\":\"account/updated\",\"params\":{}}' '{\"id\":1,\"result\":{}}'; read request; printf '%s\\n' '{\"id\":1,\"result\":{\"late\":true}}' '{\"id\":2,\"result\":{\"current\":true}}'"
        let process = try StdioProcess(url: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], timeout: 2)
        defer { process.close() }
        _ = try process.request(id: 1, method: "initialize", params: [:])
        XCTAssertEqual(process.accountGeneration, 1)
        let result = try process.request(id: 2, method: "account/read", params: [:])
        XCTAssertEqual(try JSONSerialization.jsonObject(with: result) as? [String: Bool], ["current": true])
    }
    func testPendingAccountNotificationIsConsumedBeforePublication() throws {
        let script = "read request; printf '%s\\n' '{\"id\":4,\"result\":{}}' '{\"method\":\"account/updated\",\"params\":{}}'; read request"
        let process = try StdioProcess(url: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], timeout: 2)
        defer { process.close() }
        _ = try process.request(id: 4, method: "account/read", params: [:])
        try process.observePendingNotifications()
        XCTAssertEqual(process.accountGeneration, 1)
    }
    func testFullReadRestartsAfterStartupAndMidUsageNotifications() throws {
        let script = #"""
        read request
        printf '%s\n' '{"method":"account/updated","params":{}}' '{"id":2,"result":{"account":{"type":"chatgpt","planType":"future"}}}'
        read request
        printf '%s\n' '{"id":3,"result":{"account":{"type":"chatgpt","planType":"future"}}}'
        read request
        printf '%s\n' '{"method":"account/updated","params":{}}' '{"id":4,"result":{"rateLimits":{"primary":{"usedPercent":99}}}}'
        read request
        printf '%s\n' '{"id":4,"result":{"rateLimits":{"primary":{"usedPercent":99}}}}' '{"id":5,"result":{"account":{"type":"chatgpt","planType":"future"}}}'
        read request
        printf '%s\n' '{"id":6,"result":{"rateLimits":{"primary":{"usedPercent":10}}}}'
        read request
        printf '%s\n' '{"id":7,"result":{"account":{"type":"chatgpt","planType":"future"}}}'
        read request
        """#
        let process = try StdioProcess(url: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], timeout: 2)
        defer { process.close() }
        let snapshot = try SnapshotReader.read(executable: "/test", version: "test",
                                               generation: { process.accountGeneration },
                                               finishRead: process.observePendingNotifications,
                                               verifiedAt: process.checkedInstant,
                                               request: process.request)
        XCTAssertEqual(process.accountGeneration, 2)
        XCTAssertEqual(snapshot.usage.main?.primary?.remaining, 90)
    }
    private func assertTimeout<T>(_ operation: @autoclosure () throws -> T, line: UInt = #line) {
        XCTAssertThrowsError(try operation(), line: line) {
            guard case ClientError.timeout = $0 else { return XCTFail("Expected timeout", line: line) }
        }
    }
    func testExpiredProcessRejectsReadyOutputAndFurtherIO() throws {
        var now = ContinuousClock.now
        let script = #"printf 'ready\npending\n'; read request"#
        let process = try StdioProcess(url: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script],
                                       timeout: 5, instant: { now })
        defer { process.close() }
        XCTAssertEqual(try process.line(), Data("ready".utf8))
        now += .seconds(5)
        assertTimeout(try process.line())
        assertTimeout(try process.observePendingNotifications())
        assertTimeout(try process.send([:]))
    }
    func testSleepBetweenUsageAndClosingAccountReadRejectsSnapshot() {
        assertTimeout(try timedExchange(from: .now, afterUsage: .seconds(600)))
    }
    func testInitializationRetryAndFinalVerificationShareOneDeadline() throws {
        let start = ContinuousClock.now
        let snapshot = try timedExchange(from: start, afterDrain: .seconds(4))
        XCTAssertEqual(snapshot.acquiredAt, start + .seconds(24))
        XCTAssertEqual(snapshot.usage.main?.primary?.remaining, 75)
        assertTimeout(try timedExchange(from: start, afterDrain: .seconds(5)))
    }
    private func timedExchange(from start: ContinuousClock.Instant, afterUsage: Duration = .zero,
                               afterDrain: Duration = .zero) throws -> Snapshot {
        // Initialization and one invalidated opening read each consume ten synthetic seconds.
        let script = #"""
        read request
        printf '%s\n' '{"id":1,"result":{}}'
        read initialized
        read request
        printf '%s\n' '{"method":"account/updated","params":{}}' '{"id":2,"result":{"account":null}}'
        read request
        printf '%s\n' '{"id":3,"result":{"account":{"type":"chatgpt"}}}'
        read request
        printf '%s\n' '{"id":4,"result":{"rateLimits":{"primary":{"usedPercent":25}}}}'
        read request
        printf '%s\n' '{"id":5,"result":{"account":{"type":"chatgpt"}}}'
        read request
        """#
        var now = start
        let process = try StdioProcess(url: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], instant: { now })
        defer { process.close() }
        _ = try process.request(id: 1, method: "initialize", params: [:])
        now += .seconds(10)
        try process.send(["method": "initialized"])
        return try SnapshotReader.read(executable: "/test", version: "test",
                                       generation: { process.accountGeneration },
                                       finishRead: {
                                           try process.observePendingNotifications()
                                           now += afterDrain
                                       }, verifiedAt: process.checkedInstant) { id, method, params in
            let result = try process.request(id: id, method: method, params: params)
            if id == 2 { now += .seconds(10) }
            if method == "account/rateLimits/read" { now += afterUsage }
            return result
        }
    }
}

// Locked handoff only for observing the worker PID in lifecycle tests.
private final class ProcessObservation: @unchecked Sendable {
    private let lock = NSLock()
    private var storedPID: Int32?
    func set(_ pid: Int32) { lock.lock(); defer { lock.unlock() }; storedPID = pid }
    var pid: Int32? { lock.lock(); defer { lock.unlock() }; return storedPID }
}
extension ProcessTests {
    func testCancellationPropagatesAndReapsChild() async throws {
        let observation = ProcessObservation()
        let started = expectation(description: "worker started")
        let task = Task {
            try await AppServerClient.runWorker {
                let process = try StdioProcess(url: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "trap '' TERM; while :; do :; done"])
                defer { process.close() }
                observation.set(process.processIdentifier)
                started.fulfill()
                return try process.line()
            }
        }
        await fulfillment(of: [started], timeout: 3)
        let start = Date()
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled worker returned data") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        if let pid = observation.pid { XCTAssertEqual(kill(pid, 0), -1); XCTAssertEqual(errno, ESRCH) }
        else { XCTFail("No worker PID observed") }
    }
    func testLaunchFailureCleansUpWithoutWaitingForUnstartedProcess() {
        XCTAssertThrowsError(try StdioProcess(url: URL(fileURLWithPath: "/nonexistent-codex-usage-test"), arguments: []))
    }
}
