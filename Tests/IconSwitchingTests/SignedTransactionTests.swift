import Foundation
import AppKit
import Darwin
import XCTest
@testable import IconSwitching

@MainActor final class SignedTransactionTests: XCTestCase {
    private static let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private struct Products { let root: URL; let parent: URL; let helper: URL }
    private struct Fixture {
        let root: URL
        var app: URL { root.appendingPathComponent("QuotaTile.app") }
        func payload(_ choice: ApplicationIconChoice) -> URL { root.appendingPathComponent(".CodexUsageIconVariants/9.8.7-6/" + choice.rawValue + ".payload") }
    }
    private static func command(_ executable: String, _ arguments: [String], root: URL, timeout: TimeInterval = 30) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C", "LC_ALL": "C"]
        let log = root.appendingPathComponent(UUID().uuidString + ".log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        process.standardOutput = handle; process.standardError = handle
        try process.run()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        if process.isRunning { process.terminate(); throw IconSwitchError.helperTimeout }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            XCTFail("Isolated tool failed: " + String(decoding: (try? Data(contentsOf: log)) ?? Data(), as: UTF8.self))
            return process.terminationStatus
        }
        return process.terminationStatus
    }
    private static let products: Result<Products, Error> = Result {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CodexUsage.IconSwitching.Products." + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let sources = try FileManager.default.contentsOfDirectory(at: repository.appendingPathComponent("Sources/IconSwitching"), includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }.map(\.path).sorted()
        let parentSource = root.appendingPathComponent("Parent.swift")
        try """
        import Foundation
        import Darwin
        @main struct FixtureParent {
            static func main() async {
                do {
                    let executable = URL(fileURLWithPath: try IconFiles.executablePath(getpid()))
                    let app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                    let root = app.deletingLastPathComponent()
                    let lease = try IconSwitchLease.acquire(appURL: app)
                    if CommandLine.arguments.count == 3, ["--switch", "--cancel"].contains(CommandLine.arguments[1]),
                       let choice = ApplicationIconChoice(rawValue: CommandLine.arguments[2]) {
                        let request = try IconSwitchTransaction.prepare(appURL: app, choice: choice, lease: lease)
                        let helper = try await IconSwitchTransaction.launchHelper(request: request, lease: lease)
                        try (request.transactionPath + "\\n" + String(helper)).write(to: root.appendingPathComponent("handoff.txt"), atomically: true, encoding: .utf8)
                        try await Task.sleep(for: .milliseconds(400))
                        if CommandLine.arguments[1] == "--cancel" { try await IconSwitchTransaction.cancelHelper(request: request, pid: helper) }
                    } else {
                        try IconPackageValidator.metadata(at: app).choice.rawValue.write(to: root.appendingPathComponent("started.txt"), atomically: true, encoding: .utf8)
                    }
                    lease.close()
                    exit(0)
                } catch {
                    exit(2)
                }
            }
        }
        """.write(to: parentSource, atomically: true, encoding: .utf8)
        let helperSource = root.appendingPathComponent("Helper.swift")
        try """
        import Foundation
        import Darwin
        @main struct FixtureHelper {
            static func main() {
                guard CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--request" else { exit(2) }
                do {
                    let own = URL(fileURLWithPath: try IconFiles.executablePath(getpid()))
                    let transaction = URL(fileURLWithPath: CommandLine.arguments[2]).deletingLastPathComponent()
                    if FileManager.default.fileExists(atPath: transaction.deletingLastPathComponent().appendingPathComponent("exit-after-ready").path) {
                        // Isolated failure injection: a trusted helper dies after acknowledging.
                        try IconFiles.write(IconSwitchStatus(state: "ready"), to: transaction.appendingPathComponent("ready.json"))
                        exit(2)
                    }
                    _ = try IconSwitchTransaction.runHelper(requestURL: URL(fileURLWithPath: CommandLine.arguments[2]), executableURL: own)
                    exit(0)
                } catch { exit(2) }
            }
        }
        """.write(to: helperSource, atomically: true, encoding: .utf8)
        let parent = root.appendingPathComponent("CodexUsage"), helper = root.appendingPathComponent("CodexUsageIconHelper")
        _ = try command("/usr/bin/xcrun", ["swiftc", "-swift-version", "6", "-parse-as-library"] + sources + [parentSource.path, "-o", parent.path], root: root)
        _ = try command("/usr/bin/xcrun", ["swiftc", "-swift-version", "6", "-parse-as-library"] + sources + [helperSource.path, "-o", helper.path], root: root)
        _ = try command("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", "local.personal.CodexUsage.IconHelper", "--options", "runtime", helper.path], root: root)
        return Products(root: root, parent: parent, helper: helper)
    }
    private func fixture() throws -> Fixture {
        let products = try Self.products.get()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CodexUsage.IconSwitching.Fixture." + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let fixture = Fixture(root: root)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".CodexUsageIconVariants/9.8.7-6"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for choice in ApplicationIconChoice.allCases {
            let stage = root.appendingPathComponent(choice.rawValue + ".app")
            for directory in ["Contents/MacOS", "Contents/Helpers", "Contents/Resources"] {
                try FileManager.default.createDirectory(at: stage.appendingPathComponent(directory), withIntermediateDirectories: true)
            }
            try FileManager.default.copyItem(at: products.parent, to: stage.appendingPathComponent("Contents/MacOS/CodexUsage"))
            try FileManager.default.copyItem(at: products.helper, to: stage.appendingPathComponent(IconFiles.helperPath))
            for icon in ApplicationIconChoice.allCases {
                for ext in ["icns", "png"] {
                    let filename = icon.resource + "." + ext
                    try FileManager.default.copyItem(at: Self.repository.appendingPathComponent("Resources/AppIcons/" + filename), to: stage.appendingPathComponent("Contents/Resources/" + filename))
                }
            }
            let plist: [String: Any] = ["CFBundleIdentifier": "local.personal.CodexUsage", "CFBundleExecutable": "CodexUsage", "CFBundlePackageType": "APPL", "CFBundleName": "QuotaTile", "CFBundleShortVersionString": "9.8.7", "CFBundleVersion": "6", "CFBundleIconFile": choice.resource, "LSUIElement": true]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: stage.appendingPathComponent("Contents/Info.plist"))
            _ = try Self.command("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", "local.personal.CodexUsage", "--options", "runtime", stage.path], root: root)
            try FileManager.default.moveItem(at: stage, to: fixture.payload(choice))
        }
        try FileManager.default.copyItem(at: fixture.payload(.midnight), to: fixture.app)
        return fixture
    }
    private func request(_ fixture: Fixture, choice: ApplicationIconChoice = .lightFrosted) throws -> (IconSwitchLease, IconSwitchRequest) {
        let lease = try IconSwitchLease.acquire(appURL: fixture.app)
        do { return (lease, try IconSwitchTransaction.prepare(appURL: fixture.app, choice: choice, lease: lease)) }
        catch { lease.close(); throw error }
    }
    func testSignedFourWayAtomicExchangeRetainsExactResourcesPolicyAndChoice() throws {
        let fixture = try fixture()
        try IconPackageValidator.validate(current: fixture.app, candidate: fixture.payload(.lightFrosted))
        for choice in [ApplicationIconChoice.graphite, .lightFrosted, .boreal, .midnight] {
            let (lease, request) = try request(fixture, choice: choice)
            defer { lease.close() }
            var operations = IconSwitchTransaction.Operations(); operations.parentWait = { _ in }
            try IconSwitchTransaction.exchange(request, lease: lease, operations: operations)
            XCTAssertEqual(try IconPackageValidator.metadata(at: fixture.app).choice, choice)
            XCTAssertEqual(try IconPackageValidator.digest(at: fixture.app), request.candidateDigest)
            XCTAssertEqual(try IconPackageValidator.digest(at: request.transactionURL.appendingPathComponent("candidate.app")), request.currentDigest)
            XCTAssertEqual(try IconSwitchTransaction.readStatus(request.transactionURL.appendingPathComponent("result.json")).state, "committed")
            try IconPackageValidator.validate(current: fixture.app, candidate: fixture.payload(choice))
            try IconSwitchTransaction.recordRestartRequested(request)
            try IconSwitchTransaction.recordRestartResult(request, succeeded: false)
            XCTAssertEqual(try IconSwitchTransaction.readStatus(request.transactionURL.appendingPathComponent("result.json")).error, .restartFailed)
            // Once launching was requested, failure records status without exchanging back.
            XCTAssertEqual(try IconPackageValidator.digest(at: fixture.app), request.candidateDigest)
            lease.close()
        }
    }
    func testSignedChmodOnlyMainAndHelperDamageRejectsBeforeQuitAndRestores() throws {
        let fixture = try fixture()
        let original = try IconPackageValidator.digest(at: fixture.app)
        let lease = try IconSwitchLease.acquire(appURL: fixture.app)
        defer { lease.close() }
        for package in [fixture.app, fixture.payload(.lightFrosted)] {
            let packageDigest = try IconPackageValidator.digest(at: package)
            for path in ["Contents/MacOS/CodexUsage", IconFiles.helperPath] {
                let executable = package.appendingPathComponent(path)
                let mode = try IconFiles.attributes(executable).st_mode & 0o7777
                let bytes = try IconFiles.readFile(in: package, path: path)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: executable.path)
                // macOS signing authenticates bytes, while these unusable execution modes remain valid.
                _ = try IconPackageValidator.signature(package, identifier: "local.personal.CodexUsage")
                XCTAssertEqual(try IconFiles.readFile(in: package, path: path), bytes)
                XCTAssertNotEqual(try IconPackageValidator.digest(at: package), packageDigest)
                XCTAssertThrowsError(try IconPackageValidator.validate(current: fixture.app, candidate: fixture.payload(.lightFrosted))) {
                    XCTAssertEqual($0 as? IconSwitchError, .invalidPackage)
                }
                XCTAssertThrowsError(try IconSwitchTransaction.prepare(appURL: fixture.app, choice: .lightFrosted, lease: lease)) {
                    XCTAssertEqual($0 as? IconSwitchError, .invalidPackage)
                }
                XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path)
                    .contains(where: { $0.hasPrefix(".CodexUsageIconSwitch-") }))
                try FileManager.default.setAttributes([.posixPermissions: Int(mode)], ofItemAtPath: executable.path)
                try IconPackageValidator.validate(current: fixture.app, candidate: fixture.payload(.lightFrosted))
                XCTAssertEqual(try IconPackageValidator.digest(at: package), packageDigest)
                XCTAssertEqual(try IconPackageValidator.digest(at: fixture.app), original)
                XCTAssertTrue(FileManager.default.isExecutableFile(atPath: executable.path))
            }
        }
    }
    func testPermissionInventoryAuthenticatesRootDirectoriesAndResourcesButNotMtime() throws {
        let fixture = try fixture(), candidate = fixture.payload(.lightFrosted)
        let baseline = try IconPackageValidator.digest(at: candidate)
        for path in ["", "Contents/MacOS", "Contents/Helpers", "Contents/Resources/TwinHorizonMidnight.png", "Contents/Info.plist"] {
            let item = path.isEmpty ? candidate : candidate.appendingPathComponent(path)
            let attributes = try IconFiles.attributes(item), mode = attributes.st_mode & 0o7777
            let changed: Int = attributes.st_mode & S_IFMT == S_IFDIR ? (mode == 0o700 ? 0o750 : 0o700) : (mode == 0o600 ? 0o640 : 0o600)
            try FileManager.default.setAttributes([.posixPermissions: changed], ofItemAtPath: item.path)
            _ = try IconPackageValidator.signature(candidate, identifier: "local.personal.CodexUsage")
            XCTAssertNotEqual(try IconPackageValidator.digest(at: candidate), baseline)
            XCTAssertThrowsError(try IconPackageValidator.validate(current: fixture.app, candidate: candidate)) {
                XCTAssertEqual($0 as? IconSwitchError, .unexpectedFiles)
            }
            try FileManager.default.setAttributes([.posixPermissions: Int(mode)], ofItemAtPath: item.path)
            try IconPackageValidator.validate(current: fixture.app, candidate: candidate)
            XCTAssertEqual(try IconPackageValidator.digest(at: candidate), baseline)
        }
        let previous = try FileManager.default.attributesOfItem(atPath: candidate.path)[.modificationDate]
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: candidate.path)
        XCTAssertEqual(try IconPackageValidator.digest(at: candidate), baseline)
        try IconPackageValidator.validate(current: fixture.app, candidate: candidate)
        if let previous { try FileManager.default.setAttributes([.modificationDate: previous], ofItemAtPath: candidate.path) }
    }
    private func raster(_ image: NSImage) throws -> (Data, Data) {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 128, pixelsHigh: 128,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 512, bitsPerPixel: 32))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        let pixels = try XCTUnwrap(bitmap.bitmapData)
        memset(pixels, 0, 128 * 512)
        NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: 128, height: 128), from: .zero, operation: .copy, fraction: 1)
        context.flushGraphics()
        let data = Data(bytes: pixels, count: 128 * 512)
        XCTAssertTrue(stride(from: 3, to: data.count, by: 4).contains(where: { data[$0] != 0 }), "An empty raster cannot establish appearance")
        return (data, try XCTUnwrap(bitmap.representation(using: .png, properties: [:])))
    }
    func testPublicFileIconGetterRendersAllChoicesAfterAtomicPublication() throws {
        let fixture = try fixture()
        let output = try Self.products.get().root.appendingPathComponent("file-icon-renders")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        var observed: [ApplicationIconChoice: Data] = [:]
        let initial = try raster(NSWorkspace.shared.icon(forFile: fixture.app.path))
        observed[.midnight] = initial.0; try initial.1.write(to: output.appendingPathComponent("midnight-before.png"))
        for choice in [ApplicationIconChoice.graphite, .lightFrosted, .boreal, .midnight] {
            let (lease, request) = try request(fixture, choice: choice)
            defer { lease.close() }
            let expected = try raster(NSWorkspace.shared.icon(forFile: request.transactionURL.appendingPathComponent("candidate.app").path))
            var operations = IconSwitchTransaction.Operations(); operations.parentWait = { _ in }
            try IconSwitchTransaction.exchange(request, lease: lease, operations: operations)
            let file = try raster(NSWorkspace.shared.icon(forFile: fixture.app.path))
            let deltas = zip(file.0, expected.0).map { abs(Int($0.0) - Int($0.1)) }
            try expected.1.write(to: output.appendingPathComponent(choice.rawValue + "-expected.png"))
            // IconServices introduces observed 8-bit colour rounding; sealed ICNS bytes remain exact.
            XCTAssertLessThanOrEqual(deltas.max() ?? 0, 2)
            XCTAssertLessThanOrEqual(Double(deltas.reduce(0, +)) / Double(deltas.count), 0.01)
            if choice != .midnight { XCTAssertNotEqual(file.0, observed[.midnight]) }
            else { XCTAssertNotEqual(file.0, observed[.lightFrosted]) }
            observed[choice] = file.0
            try file.1.write(to: output.appendingPathComponent(choice.rawValue + "-after.png"))
            _ = try IconPackageValidator.signature(fixture.app, identifier: "local.personal.CodexUsage")
            lease.close()
        }
    }
    func testPostExchangeVerificationFailureRollsBackWithoutLaunch() throws {
        let fixture = try fixture(), (lease, request) = try request(fixture)
        defer { lease.close() }
        var operations = IconSwitchTransaction.Operations(); operations.parentWait = { _ in }; operations.verifyPublished = { _ in throw IconSwitchError.verificationFailed }
        XCTAssertThrowsError(try IconSwitchTransaction.exchange(request, lease: lease, operations: operations)) { XCTAssertEqual($0 as? IconSwitchError, .verificationFailed) }
        XCTAssertEqual(try IconPackageValidator.digest(at: fixture.app), request.currentDigest)
        XCTAssertEqual(try IconSwitchTransaction.readStatus(request.transactionURL.appendingPathComponent("result.json")).state, "rolled-back")
        _ = try IconPackageValidator.signature(fixture.app, identifier: "local.personal.CodexUsage")
    }
    func testTamperedUnknownSymlinkAndDifferentCodeCandidatesAreRejected() throws {
        let fixture = try fixture(), candidate = fixture.payload(.lightFrosted)
        let plistURL = candidate.appendingPathComponent("Contents/Info.plist")
        let original = try Data(contentsOf: plistURL)
        var plist = try IconPackageValidator.plist(candidate); plist["CFBundleIconFile"] = "Unknown"
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: plistURL)
        XCTAssertThrowsError(try IconPackageValidator.validate(current: fixture.app, candidate: candidate))
        try original.write(to: plistURL)
        let png = candidate.appendingPathComponent("Contents/Resources/TwinHorizonMidnight.png"), originalPNG = try Data(contentsOf: png)
        try Data([0]).write(to: png)
        XCTAssertThrowsError(try IconPackageValidator.validate(current: fixture.app, candidate: candidate))
        try originalPNG.write(to: png)
        try FileManager.default.removeItem(at: png)
        try FileManager.default.createSymbolicLink(at: png, withDestinationURL: Self.repository.appendingPathComponent("Resources/AppIcons/TwinHorizonMidnight.png"))
        XCTAssertThrowsError(try IconPackageValidator.validate(current: fixture.app, candidate: candidate))
        try FileManager.default.removeItem(at: png); try originalPNG.write(to: png)
        let main = candidate.appendingPathComponent("Contents/MacOS/CodexUsage"), products = try Self.products.get()
        try FileManager.default.removeItem(at: main); try FileManager.default.copyItem(at: products.helper, to: main)
        _ = try Self.command("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", "local.personal.CodexUsage", "--options", "runtime", candidate.path], root: fixture.root)
        XCTAssertThrowsError(try IconPackageValidator.validate(current: fixture.app, candidate: candidate)) { XCTAssertEqual($0 as? IconSwitchError, .differentExecutable) }
    }
    func testMissingRuntimeEntitlementsAndForeignSigningPolicyAreRejected() throws {
        let fixture = try fixture(), candidate = fixture.payload(.lightFrosted)
        _ = try Self.command("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", "local.personal.CodexUsage", candidate.path], root: fixture.root)
        XCTAssertThrowsError(try IconPackageValidator.validate(current: fixture.app, candidate: candidate)) { XCTAssertEqual($0 as? IconSwitchError, .signatureInvalid) }
        let entitlements = fixture.root.appendingPathComponent("entitlements.plist")
        try PropertyListSerialization.data(fromPropertyList: ["com.apple.security.cs.allow-jit": true], format: .xml, options: 0).write(to: entitlements)
        _ = try Self.command("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", "local.personal.CodexUsage", "--options", "runtime", "--entitlements", entitlements.path, candidate.path], root: fixture.root)
        XCTAssertThrowsError(try IconPackageValidator.validate(current: fixture.app, candidate: candidate)) { XCTAssertEqual($0 as? IconSwitchError, .signatureInvalid) }
        _ = try Self.command("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", "foreign.identifier", "--options", "runtime", candidate.path], root: fixture.root)
        XCTAssertThrowsError(try IconPackageValidator.validate(current: fixture.app, candidate: candidate)) { XCTAssertEqual($0 as? IconSwitchError, .signatureInvalid) }
    }
    func testRunningTargetAndParentTimeoutRejectBeforeAnyExchange() throws {
        let fixture = try fixture(), (lease, request) = try request(fixture)
        defer { lease.close() }
        var running = IconSwitchTransaction.Operations(); running.parentWait = { _ in }; running.running = { _ in true }
        XCTAssertThrowsError(try IconSwitchTransaction.exchange(request, lease: lease, operations: running)) { XCTAssertEqual($0 as? IconSwitchError, .appRunning) }
        XCTAssertThrowsError(try IconSwitchTransaction.waitForParentExit(request, deadline: Date())) { XCTAssertEqual($0 as? IconSwitchError, .parentTimeout) }
        XCTAssertEqual(try IconPackageValidator.digest(at: fixture.app), request.currentDigest)
        XCTAssertFalse(FileManager.default.fileExists(atPath: request.transactionURL.appendingPathComponent("result.json").path))
        XCTAssertThrowsError(try IconSwitchLease.acquire(appURL: fixture.app)) { XCTAssertEqual($0 as? IconSwitchError, .busy) }
    }
    func testChangesDuringParentWaitAreRevalidatedBeforeExchange() throws {
        for failure in ["cancel", "candidate", "missing-target"] {
            let fixture = try fixture(), (lease, request) = try request(fixture)
            defer { lease.close() }
            let retained = fixture.root.appendingPathComponent("retained.app")
            var operations = IconSwitchTransaction.Operations()
            operations.parentWait = { request in
                switch failure {
                case "cancel": try IconSwitchTransaction.cancel(request)
                case "candidate":
                    try Data([0]).write(to: request.transactionURL.appendingPathComponent("candidate.app/Contents/Resources/TwinHorizonMidnight.png"))
                default: try FileManager.default.moveItem(at: fixture.app, to: retained)
                }
            }
            operations.running = { _ in XCTFail("Invalidated request must fail before the publication gate"); return false }
            XCTAssertThrowsError(try IconSwitchTransaction.exchange(request, lease: lease, operations: operations)) {
                let expected: IconSwitchError = failure == "cancel" ? .cancelled : failure == "candidate" ? .signatureInvalid : .invalidRequest
                XCTAssertEqual($0 as? IconSwitchError, expected)
            }
            let original = failure == "missing-target" ? retained : fixture.app
            XCTAssertEqual(try IconPackageValidator.digest(at: original), request.currentDigest)
            _ = try IconPackageValidator.signature(original, identifier: "local.personal.CodexUsage")
            XCTAssertFalse(FileManager.default.fileExists(atPath: request.transactionURL.appendingPathComponent("result.json").path))
        }
    }
    func testAuthenticatedHelperReadyHandoffKeepsLeaseThroughNormalExitAndCommits() async throws {
        let fixture = try fixture()
        let process = Process(); process.executableURL = fixture.app.appendingPathComponent("Contents/MacOS/CodexUsage")
        process.arguments = ["--switch", "light-frosted"]; process.environment = ["LANG": "C", "LC_ALL": "C"]
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try process.run()
        let marker = fixture.root.appendingPathComponent("handoff.txt"), deadline = Date().addingTimeInterval(20)
        while !FileManager.default.fileExists(atPath: marker.path), process.isRunning, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path), "Fixture parent must receive authenticated helper-ready before exiting")
        XCTAssertTrue(process.isRunning)
        XCTAssertTrue(try IconSwitchTransaction.targetRunning(fixture.app))
        XCTAssertThrowsError(try IconSwitchLease.acquire(appURL: fixture.app)) { XCTAssertEqual($0 as? IconSwitchError, .busy) }
        while process.isRunning && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(process.isRunning); XCTAssertEqual(process.terminationStatus, 0)
        let parts = try String(contentsOf: marker, encoding: .utf8).split(separator: "\n")
        let transaction = URL(fileURLWithPath: String(try XCTUnwrap(parts.first)))
        let result = transaction.appendingPathComponent("result.json")
        while (try? IconSwitchTransaction.readStatus(result))?.state != "committed", Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(try IconSwitchTransaction.readStatus(result).state, "committed")
        XCTAssertEqual(try IconPackageValidator.metadata(at: fixture.app).choice, .lightFrosted)
        try IconPackageValidator.validate(current: fixture.app, candidate: fixture.payload(.lightFrosted))
        let helperPID = try XCTUnwrap(parts.last.flatMap { Int32($0) })
        while kill(helperPID, 0) == 0 && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(kill(helperPID, 0) == -1 && errno == ESRCH)
        let lease = try IconSwitchLease.acquire(appURL: fixture.app); lease.close()
        _ = try Self.command(fixture.app.appendingPathComponent("Contents/MacOS/CodexUsage").path, [], root: fixture.root)
        XCTAssertEqual(try String(contentsOf: fixture.root.appendingPathComponent("started.txt"), encoding: .utf8), "light-frosted")
    }
    func testHelperRejectsUnauthenticatedRequestWithoutInheritedLease() throws {
        let fixture = try fixture(), (lease, request) = try request(fixture)
        defer { lease.close() }
        let process = Process(); process.executableURL = fixture.app.appendingPathComponent(IconFiles.helperPath)
        process.arguments = ["--request", request.requestURL.path]; process.environment = ["LANG": "C", "LC_ALL": "C"]
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try process.run()
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        XCTAssertFalse(process.isRunning); XCTAssertEqual(process.terminationStatus, 2)
        XCTAssertEqual(try IconPackageValidator.digest(at: fixture.app), request.currentDigest)
        XCTAssertFalse(FileManager.default.fileExists(atPath: request.transactionURL.appendingPathComponent("ready.json").path))
    }
    func testHelperExitedAfterReadyIsRejectedAndReapedWithoutExchange() async throws {
        let fixture = try fixture(), (lease, request) = try request(fixture)
        defer { lease.close() }
        try Data().write(to: fixture.root.appendingPathComponent("exit-after-ready"))
        let pid = try lease.spawn(request)
        defer {
            var status: Int32 = 0
            if waitpid(pid, &status, WNOHANG) == 0 {
                kill(pid, SIGKILL) // Only this test's still-running fixture child.
                _ = waitpid(pid, &status, 0)
            }
        }
        // Observe exit without reaping, so the readiness decision is deterministic
        // and does not depend on winning a sub-50 ms polling race.
        let deadline = Date().addingTimeInterval(3)
        while case .present = try IconParentIdentity.observe(pid), Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        if case .present = try IconParentIdentity.observe(pid) { XCTFail("Fixture helper did not exit"); return }
        XCTAssertEqual(try IconSwitchTransaction.readStatus(request.transactionURL.appendingPathComponent("ready.json")).state, "ready")
        XCTAssertThrowsError(try IconSwitchTransaction.helperIsReady(request: request, pid: pid)) {
            XCTAssertEqual($0 as? IconSwitchError, .helperUnavailable)
        }
        var status: Int32 = 0
        XCTAssertEqual(waitpid(pid, &status, WNOHANG), -1)
        XCTAssertEqual(errno, ECHILD)
        XCTAssertEqual(kill(pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
        XCTAssertEqual(try IconPackageValidator.digest(at: fixture.app), request.currentDigest)
        XCTAssertEqual(try IconPackageValidator.digest(at: request.transactionURL.appendingPathComponent("candidate.app")), request.candidateDigest)
        XCTAssertFalse(FileManager.default.fileExists(atPath: request.transactionURL.appendingPathComponent("result.json").path))
    }
    func testCancellationAfterReadyReapsOwnedHelperAndLeavesOriginalUsable() throws {
        let fixture = try fixture()
        let original = try IconPackageValidator.digest(at: fixture.app)
        _ = try Self.command(fixture.app.appendingPathComponent("Contents/MacOS/CodexUsage").path, ["--cancel", "light-frosted"], root: fixture.root)
        let parts = try String(contentsOf: fixture.root.appendingPathComponent("handoff.txt"), encoding: .utf8).split(separator: "\n")
        let transaction = URL(fileURLWithPath: String(try XCTUnwrap(parts.first)))
        XCTAssertEqual(try IconSwitchTransaction.readStatus(transaction.appendingPathComponent("result.json")).error, .cancelled)
        XCTAssertEqual(try IconPackageValidator.digest(at: fixture.app), original)
        let helperPID = try XCTUnwrap(parts.last.flatMap { Int32($0) })
        XCTAssertTrue(kill(helperPID, 0) == -1 && errno == ESRCH)
        let lease = try IconSwitchLease.acquire(appURL: fixture.app); lease.close()
        _ = try Self.command(fixture.app.appendingPathComponent("Contents/MacOS/CodexUsage").path, [], root: fixture.root)
        XCTAssertEqual(try String(contentsOf: fixture.root.appendingPathComponent("started.txt"), encoding: .utf8), "midnight")
    }
}
