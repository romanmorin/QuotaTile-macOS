import Foundation
import Darwin
import XCTest
@testable import IconSwitching

final class ExecutableTests: XCTestCase {
    private func exitRequest(parent: IconParentIdentity) -> IconSwitchRequest {
        IconSwitchRequest(format: 1, targetPath: "/unused/QuotaTile.app",
            transactionPath: "/unused/.CodexUsageIconSwitch-" + UUID().uuidString,
            choice: .lightFrosted, currentDigest: "", candidateDigest: "", helperDigest: "",
            parent: parent, parentDevice: 0, parentInode: 0, lockDevice: 0, lockInode: 0,
            createdAt: Date())
    }
    func testUnreapedNormalExitWaitsWithoutAuthorizingReplacement() throws {
        var pid: pid_t = 0
        let arguments = ["/bin/sleep", "0.15"].map { $0.withCString { strdup($0) } } + [nil]
        defer { arguments.forEach { free($0) } }
        let status = arguments.withUnsafeBufferPointer {
            posix_spawn(&pid, "/bin/sleep", nil, nil, $0.baseAddress, nil)
        }
        XCTAssertEqual(status, 0)
        guard status == 0 else { return }
        var reaped = false
        defer { if !reaped { var result: Int32 = 0; _ = waitpid(pid, &result, 0) } }
        let identity = try XCTUnwrap(IconParentIdentity.read(pid))
        let request = exitRequest(parent: identity)
        let deadline = Date().addingTimeInterval(3)
        var exiting = false
        while Date() < deadline {
            if case .exiting = try IconParentIdentity.observe(pid) { exiting = true; break }
            Thread.sleep(forTimeInterval: 0.005)
        }
        XCTAssertTrue(exiting, "Normal exit must expose the unreaped transition on this host")
        XCTAssertThrowsError(try IconParentIdentity.read(pid)) {
            XCTAssertEqual($0 as? IconSwitchError, .invalidRequest)
        }
        // An unreadable-but-existing PID is never permission to exchange.
        XCTAssertThrowsError(try IconSwitchTransaction.waitForParentExit(request,
            deadline: Date().addingTimeInterval(0.1))) {
            XCTAssertEqual($0 as? IconSwitchError, .parentTimeout)
        }
        var result: Int32 = 0
        XCTAssertEqual(waitpid(pid, &result, 0), pid)
        reaped = true
        XCTAssertEqual(result, 0)
        XCTAssertNil(try IconParentIdentity.read(pid))
        XCTAssertNoThrow(try IconSwitchTransaction.waitForParentExit(request,
            deadline: Date().addingTimeInterval(1)))
    }
    func testExitWaitRejectsChangedProcessStartIdentity() throws {
        let actual = try XCTUnwrap(IconParentIdentity.read(getpid()))
        let changed = IconParentIdentity(pid: actual.pid, seconds: actual.seconds + 1,
                                         microseconds: actual.microseconds)
        XCTAssertThrowsError(try IconSwitchTransaction.waitForParentExit(exitRequest(parent: changed),
            deadline: Date().addingTimeInterval(1))) {
            XCTAssertEqual($0 as? IconSwitchError, .parentChanged)
        }
    }
    private func executable(signatureLength: Int = 16) -> Data {
        var data = Data(repeating: 0, count: 64 + signatureLength)
        func word(_ offset: Int, _ value: UInt32, big: Bool = false) {
            let bytes: [UInt8] = big ? [UInt8(truncatingIfNeeded: value >> 24), UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)] :
                [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 24)]
            data.replaceSubrange(offset..<offset + 4, with: bytes)
        }
        word(0, 0xfeedfacf); word(12, 2); word(16, 1); word(20, 16)
        word(32, 0x1d); word(36, 16); word(40, 64); word(44, UInt32(signatureLength))
        word(64, 0xfade0cc0, big: true); word(68, UInt32(signatureLength), big: true)
        return data
    }
    func testOnlyBoundedTerminalSignatureAndItsLoadCommandSizeAreIgnored() throws {
        let first = executable(), second = executable(signatureLength: 32)
        XCTAssertEqual(try IconPackageValidator.normalizedExecutable(first), try IconPackageValidator.normalizedExecutable(second))
        var changed = first; changed[55] = 1
        XCTAssertNotEqual(try IconPackageValidator.normalizedExecutable(first), try IconPackageValidator.normalizedExecutable(changed))
    }
    func testFatMalformedMissingSignatureAndUnexpectedTrailingBytesAreRejected() {
        var fat = executable(); fat[0] = 0xca
        var missing = executable(); missing[32] = 0
        var badCommand = executable(); badCommand[36] = 8
        var truncated = executable(); truncated.removeLast()
        var trailing = executable(); trailing.append(1)
        for data in [Data(), fat, missing, badCommand, truncated, trailing] {
            XCTAssertThrowsError(try IconPackageValidator.normalizedExecutable(data))
        }
    }
    func testBoundedReaderRejectsSymlinkAndFIFOWithoutFollowingOrWaiting() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CodexUsage.IconRead." + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let ordinary = root.appendingPathComponent("ordinary")
        try Data([1, 2, 3]).write(to: ordinary)
        XCTAssertEqual(try IconFiles.readFile(in: root, path: "ordinary", maximum: 3), Data([1, 2, 3]))
        XCTAssertThrowsError(try IconFiles.readFile(in: root, path: "ordinary", maximum: 2))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: ordinary)
        XCTAssertThrowsError(try IconFiles.readFile(in: root, path: "link"))
        XCTAssertEqual(mkfifo(root.appendingPathComponent("fifo").path, 0o600), 0)
        XCTAssertThrowsError(try IconFiles.readFile(in: root, path: "fifo"))
    }
}
