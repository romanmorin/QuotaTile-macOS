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
                                               request: process.request)
        XCTAssertEqual(process.accountGeneration, 2)
        XCTAssertEqual(snapshot.usage.main?.primary?.remaining, 90)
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
