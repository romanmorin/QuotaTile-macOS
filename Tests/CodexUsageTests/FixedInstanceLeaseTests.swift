import Darwin
import Foundation
import XCTest
@testable import CodexUsage

final class FixedInstanceLeaseTests: XCTestCase {
    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    func testInvalidLockDoesNotReplaceItOrFallBackToAnotherFile() throws {
        let root = try fixture()
        let lock = root.appendingPathComponent("local.personal.CodexUsage.fixed-icon.lock")
        let target = root.appendingPathComponent("target")
        try Data("untouched".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: lock, withDestinationURL: target)
        XCTAssertThrowsError(try FixedInstanceLease.acquire(in: root))
        XCTAssertEqual(try Data(contentsOf: target), Data("untouched".utf8))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: lock.path), target.path)
    }

    func testDifferentProcessesContendAndCanAcquireAfterNormalAndAbruptExit() throws {
        let root = try fixture()
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        let leaseSource = sources.appendingPathComponent("CodexUsage/App/FixedInstanceLease.swift")
        let main = root.appendingPathComponent("main.swift")
        try """
        import Foundation
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let result = URL(fileURLWithPath: CommandLine.arguments[2])
        _ = readLine()
        let lease = try FixedInstanceLease.acquire(in: root)
        try Data((lease == nil ? "busy" : "owned").utf8).write(to: result, options: .atomic)
        if let lease {
            withExtendedLifetime(lease) { _ = readLine() }
        }
        """.write(to: main, atomically: true, encoding: .utf8)
        let binaryA = root.appendingPathComponent("A")
        let binaryB = root.appendingPathComponent("B")
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/swiftc")
        compiler.arguments = [leaseSource.path, main.path, "-o", binaryA.path]
        try compiler.run()
        compiler.waitUntilExit()
        XCTAssertEqual(compiler.terminationStatus, 0)
        try FileManager.default.copyItem(at: binaryA, to: binaryB)

        typealias Contender = (process: Process, input: FileHandle, result: URL)
        func contender(_ binary: URL) throws -> Contender {
            let child = Process()
            let pipe = Pipe()
            let result = root.appendingPathComponent(UUID().uuidString)
            child.executableURL = binary
            child.arguments = [root.path, result.path]
            child.standardInput = pipe
            try child.run()
            addTeardownBlock {
                try? pipe.fileHandleForWriting.close()
                if child.isRunning { child.terminate(); child.waitUntilExit() }
            }
            return (child, pipe.fileHandleForWriting, result)
        }
        func go(_ child: Contender) throws { try child.input.write(contentsOf: Data([10])) }
        func status(_ child: Contender) throws -> String {
            let deadline = Date().addingTimeInterval(5)
            while !FileManager.default.fileExists(atPath: child.result.path), child.process.isRunning,
                  Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
            return try String(contentsOf: child.result, encoding: .utf8)
        }

        let a = try contender(binaryA), b = try contender(binaryB)
        try go(a)
        try go(b)
        let statuses = try [status(a), status(b)]
        guard statuses.sorted() == ["busy", "owned"], let index = statuses.firstIndex(of: "owned") else {
            XCTFail("Expected one owner and one busy contender, got \(statuses)")
            return
        }
        let winner = [a, b][index], duplicate = [b, a][index]
        duplicate.process.waitUntilExit()
        XCTAssertEqual(duplicate.process.terminationStatus, 0)
        let lock = root.appendingPathComponent("local.personal.CodexUsage.fixed-icon.lock")
        func inode() throws -> NSNumber? {
            try FileManager.default.attributesOfItem(atPath: lock.path)[.systemFileNumber] as? NSNumber
        }
        let originalInode = try XCTUnwrap(inode())
        try winner.input.close()
        winner.process.waitUntilExit()
        XCTAssertEqual(winner.process.terminationStatus, 0)

        let next = try contender(binaryB)
        try go(next)
        XCTAssertEqual(try status(next), "owned")
        next.process.terminate()
        next.process.waitUntilExit()
        XCTAssertEqual(next.process.terminationReason, .uncaughtSignal)
        let final = try contender(binaryA)
        try go(final)
        XCTAssertEqual(try status(final), "owned")
        XCTAssertEqual(try inode(), originalInode)
        try final.input.close()
        final.process.waitUntilExit()
        XCTAssertEqual(final.process.terminationStatus, 0)
    }
}
