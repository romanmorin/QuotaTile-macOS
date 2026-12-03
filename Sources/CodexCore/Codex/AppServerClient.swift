import Foundation
import Darwin

// All blocking process work is restricted to a detached utility task.
public enum AppServerClient {
    public static func fetch() async throws -> Snapshot {
        try await runWorker { try fetchBlocking() }
    }
    static func runWorker<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        let worker = Task.detached(priority: .utility, operation: operation)
        return try await withTaskCancellationHandler {
            let result = try await worker.value
            try Task.checkCancellation()
            return result
        } onCancel: {
            worker.cancel()
        }
    }
    public static func fetchBlocking() throws -> Snapshot {
        try Task.checkCancellation()
        let url = try ExecutableLocator.locate()
        let version = try version(of: url)
        let connection = try StdioProcess(url: url, arguments: ["app-server", "--stdio", "-c", "analytics.enabled=false", "-c", "otel.exporter=\"none\"", "-c", "otel.trace_exporter=\"none\""])
        defer { connection.close() }
        let clientVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.5.7"
        _ = try connection.request(id: 1, method: "initialize", params: ["clientInfo": ["name": "personal_codex_usage", "title": "QuotaTile", "version": clientVersion], "capabilities": ["experimentalApi": false, "requestAttestation": false]])
        try connection.send(["method": "initialized"])
        return try SnapshotReader.read(executable: url.path, version: version,
                                       generation: { connection.accountGeneration },
                                       finishRead: connection.observePendingNotifications,
                                       request: connection.request)
    }
    public static func version(of url: URL) throws -> String {
        let process = try StdioProcess(url: url, arguments: ["--version"], timeout: 5)
        defer { process.close() }
        let line = try process.line()
        let value = String(data: line, encoding: .utf8) ?? ""
        // Only accept the expected public version format, never arbitrary child output.
        guard value.hasPrefix("codex-cli "), value.count < 100,
              value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || " .-_+".contains($0)) }) else { throw ClientError.unsupported }
        return value
    }
}

final class StdioProcess {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var buffer = Data()
    private let deadline: TimeInterval
    private var closed = false
    private var launched = false
    private(set) var accountGeneration: UInt64 = 0
    var processIdentifier: Int32 { process.processIdentifier }
    init(url: URL, arguments: [String], timeout: TimeInterval = 25) throws {
        try Task.checkCancellation()
        deadline = ProcessInfo.processInfo.systemUptime + timeout
        process.executableURL = url
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        // Deliberately exclude injected libraries, API keys, custom homes and proxy variables.
        let inherited = ProcessInfo.processInfo.environment
        process.environment = ["HOME": FileManager.default.homeDirectoryForCurrentUser.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": inherited["LANG"] ?? "en_US.UTF-8", "TERM": "dumb"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run(); launched = true } catch { throw ClientError.launch }
        try? output.fileHandleForWriting.close()
        try? input.fileHandleForReading.close()
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    }
    deinit { close() }
    func close() {
        guard !closed else { return }; closed = true
        try? input.fileHandleForWriting.close()
        if process.isRunning {
            process.terminate()
            let end = ProcessInfo.processInfo.systemUptime + 0.3
            while process.isRunning && ProcessInfo.processInfo.systemUptime < end { Thread.sleep(forTimeInterval: 0.01) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        if launched { process.waitUntilExit() }
        try? output.fileHandleForReading.close()
    }
    func send(_ object: [String: Any]) throws {
        try Task.checkCancellation()
        var data = try JSONSerialization.data(withJSONObject: object); data.append(10)
        do { try input.fileHandleForWriting.write(contentsOf: data) } catch { throw ClientError.terminated }
    }
    func request(id: Int, method: String, params: [String: Any]) throws -> Data {
        try send(["id": id, "method": method, "params": params])
        while true { if let result = try response(line(), id: id) { return result } }
    }
    private func response(_ data: Data, id: Int) throws -> Data? {
        try RPC.response(data, id: id) { self.accountGeneration &+= 1 }
    }
    // Include notifications already buffered/available after the closing reply.
    // This is an observation boundary, not an atomic backend identity guarantee.
    func observePendingNotifications() throws {
        while true {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw ClientError.timeout }
            if buffer.isEmpty {
                var descriptor = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
                let status = poll(&descriptor, 1, 0)
                if status < 0 { if errno == EINTR { continue }; throw ClientError.terminated }
                if status == 0 { return }
            }
            // A partial pending line must finish within the existing deadline.
            _ = try response(line(), id: -1)
        }
    }
    func line() throws -> Data {
        while true {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw ClientError.timeout }
            if let newline = buffer.firstIndex(of: 10) {
                let value = Data(buffer[..<newline]); buffer.removeSubrange(...newline)
                return value
            }
            var descriptor = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let status = poll(&descriptor, 1, 100)
            if status < 0 { if errno == EINTR { continue }; throw ClientError.terminated }
            if status == 0 { continue }
            var bytes = [UInt8](repeating: 0, count: 8192)
            let count = Darwin.read(descriptor.fd, &bytes, bytes.count)
            guard count > 0 else { throw ClientError.terminated }
            buffer.append(contentsOf: bytes.prefix(count))
            guard buffer.count <= 2 * 1024 * 1024 else { throw ClientError.malformed }
        }
    }
}
