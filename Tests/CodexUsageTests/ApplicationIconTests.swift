import AppKit
import Darwin
import XCTest
import IconSwitching
@testable import CodexUsage

@MainActor final class ApplicationIconTests: XCTestCase {
    private let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private struct Fixture {
        let root: URL
        let build: URL
        let marker: URL
        let versionBuild: String
        var app: URL { root.appendingPathComponent("dist/QuotaTile.app") }
        var plist: URL { app.appendingPathComponent("Contents/Info.plist") }
        var variants: URL {
            root.appendingPathComponent("dist/.CodexUsageIconVariants/" + versionBuild)
        }
        func swiftInvocations() throws -> [[String]] {
            try String(contentsOf: root.appendingPathComponent("swift-arguments"), encoding: .utf8)
                .split(separator: "\n").map { $0.split(separator: "\t").map(String.init) }
        }
    }

    private func fixture() throws -> Fixture {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("CodexUsage.ApplicationIconTests." + UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        let resolved = try XCTUnwrap(realpath(temporary.path, nil))
        defer { free(resolved) }
        let root = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let build = root.appendingPathComponent("synthetic-build")
        let mockBin = root.appendingPathComponent("mock-bin")
        for path in ["Resources/AppIcons", "Tools/BuildLease", "Tools/PublishFixedPackage",
                     "synthetic-build/CodexUsage_CodexUsage.bundle", "mock-bin"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        let artwork = ApplicationIconChoice.allCases.flatMap { choice in
            ["icns", "png"].map { "Resources/AppIcons/" + choice.resource + "." + $0 }
        }
        for path in ["build-app.sh", "Tools/BuildLease/main.swift", "Tools/PublishFixedPackage/main.swift",
                     "Resources/Info.plist", "LICENSE", "THIRD_PARTY_NOTICES.md"] + artwork {
            try Data(contentsOf: repository.appendingPathComponent(path)).write(to: root.appendingPathComponent(path))
        }
        try Data(contentsOf: repository.appendingPathComponent("Sources/CodexUsage/Resources/Translations.json"))
            .write(to: build.appendingPathComponent("CodexUsage_CodexUsage.bundle/Translations.json"))
        // A tiny system Mach-O stands in for build output; no utility code or account service runs.
        for product in ["CodexUsage", "CodexUsageIconHelper"] {
            try Data(contentsOf: URL(fileURLWithPath: "/usr/bin/true")).write(to: build.appendingPathComponent(product))
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: build.appendingPathComponent(product).path)
        }
        let mock = mockBin.appendingPathComponent("swift")
        try """
        #!/bin/bash
        set -eu
        "$ICON_TEST_ROOT/mock-bin/assert-build-lease" swift
        printf '%s\\t' "$@" >> "$ICON_TEST_ROOT/swift-arguments"
        printf '\\n' >> "$ICON_TEST_ROOT/swift-arguments"
        if [[ "$*" == *"--show-bin-path"* ]]; then
            printf '%s\\n' "$ICON_TEST_BIN_DIR"
        else
            printf '%s\\n' 'build invoked' >> "$ICON_TEST_BUILD_MARKER"
            if [[ "${ICON_TEST_CREATE_FIXED_OUTPUT:-}" == 1 ]]; then
                mkdir "$ICON_TEST_ROOT/dist-fixed"
                printf '%s' 'competing output' > "$ICON_TEST_ROOT/dist-fixed/sentinel"
            fi
        fi
        """.write(to: mock, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mock.path)
        let move = mockBin.appendingPathComponent("mv")
        try """
        #!/bin/bash
        set -eu
        "$ICON_TEST_ROOT/mock-bin/assert-build-lease" mv "$@"
        case "${ICON_TEST_FAIL_PUBLISH:-}" in
            app) if [[ "$2" == "$ICON_TEST_ROOT/dist/QuotaTile.app" && "$1" == */.build-stage.*/"QuotaTile.app" ]]; then exit 1; fi ;;
            variants) if [[ "$2" == "$ICON_TEST_ROOT"/dist/.CodexUsageIconVariants/* && "$1" == */.build-stage.*/variants ]]; then exit 1; fi ;;
        esac
        exec /bin/mv "$@"
        """.write(to: move, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: move.path)
        let leaseCheck = mockBin.appendingPathComponent("assert-build-lease")
        try """
        #!/bin/bash
        set -eu
        [[ "${ICON_TEST_ASSERT_LEASE:-}" == 1 ]] || exit 0
        if output="$(/usr/bin/swift "$ICON_TEST_ROOT/Tools/BuildLease/main.swift" --acquire "$ICON_TEST_ROOT" --help 2>&1)"; then
            printf '%s\\n' 'Build lease was released before the operation finished.' >&2
            exit 97
        fi
        [[ "$output" == *'An application icon change or another build is in progress.'* ]] || { printf '%s\\n' "$output" >&2; exit 98; }
        printf '%s\\n' "$*" >> "$ICON_TEST_ROOT/lease-check-marker"
        """.write(to: leaseCheck, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: leaseCheck.path)
        let remove = mockBin.appendingPathComponent("rm")
        try """
        #!/bin/bash
        set -eu
        "$ICON_TEST_ROOT/mock-bin/assert-build-lease" rm "$@"
        exec /bin/rm "$@"
        """.write(to: remove, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: remove.path)
        let info = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: root.appendingPathComponent("Resources/Info.plist")), options: [], format: nil) as? [String: Any])
        let version = try XCTUnwrap(info["CFBundleShortVersionString"] as? String)
        let number = try XCTUnwrap(info["CFBundleVersion"] as? String)
        return Fixture(root: root, build: build, marker: root.appendingPathComponent("build-marker"), versionBuild: version + "-" + number)
    }

    private func run(_ executable: String, _ arguments: [String], fixture: Fixture,
                     overrides: [String: String] = [:]) throws -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = fixture.root
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = fixture.root.appendingPathComponent("mock-bin").path + ":/usr/bin:/bin:/usr/sbin:/sbin"
        environment["ICON_TEST_BIN_DIR"] = fixture.build.path
        environment["ICON_TEST_BUILD_MARKER"] = fixture.marker.path
        environment["ICON_TEST_ROOT"] = fixture.root.path
        environment["CODE_SIGN_IDENTITY"] = "-"
        environment.merge(overrides) { _, new in new }
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let deadline = Date().addingTimeInterval(20)
        while process.isRunning && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        if process.isRunning {
            process.terminate()
            XCTFail("Isolated package check exceeded its deadline")
        }
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }

    private func build(_ arguments: [String], fixture: Fixture, icon: String) throws {
        let result = try run("/bin/bash", [fixture.root.appendingPathComponent("build-app.sh").path] + arguments, fixture: fixture)
        XCTAssertEqual(result.0, 0, result.1)
        // Bundle caches Info.plist at a reused path in this test process. A real rebuild requires
        // quitting the utility; inspect each replacement on disk and test AppInfo in fresh fixtures.
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: fixture.plist), options: [], format: nil) as? [String: Any])
        XCTAssertEqual(plist["CFBundleIconFile"] as? String, icon)
        XCTAssertEqual(plist["CFBundleName"] as? String, "QuotaTile")
        XCTAssertEqual(plist["CFBundleDisplayName"] as? String, "QuotaTile")
        XCTAssertEqual(plist["CFBundleIdentifier"] as? String, "local.personal.CodexUsage")
        XCTAssertEqual(plist["CFBundleExecutable"] as? String, "CodexUsage")
        XCTAssertNil(plist["QuotaTilePackageMode"], "Private packages retain the legacy metadata")
        let resources = fixture.app.appendingPathComponent("Contents/Resources")
        XCTAssertTrue(NSImage(contentsOf: resources.appendingPathComponent(icon + ".icns"))?.isValid == true)
        XCTAssertEqual(try Data(contentsOf: resources.appendingPathComponent(icon + ".icns")),
                       try Data(contentsOf: repository.appendingPathComponent("Resources/AppIcons/" + icon + ".icns")))
        for name in ApplicationIconChoice.allCases.map(\.resource) {
            for ext in ["icns", "png"] {
                XCTAssertEqual(try Data(contentsOf: resources.appendingPathComponent(name + "." + ext)),
                               try Data(contentsOf: repository.appendingPathComponent("Resources/AppIcons/" + name + "." + ext)))
            }
        }
        let signature = try run("/usr/bin/codesign", ["--verify", "--strict", "--deep", "--all-architectures", fixture.app.path], fixture: fixture)
        XCTAssertEqual(signature.0, 0, signature.1)
        try assertVariants(fixture)
    }

    private func tree(_ root: URL) throws -> [String: Data] {
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]))
        var files: [String: Data] = [:]
        for case let file as URL in enumerator {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            XCTAssertFalse(values.isSymbolicLink == true, file.path)
            if values.isRegularFile == true { files[String(file.path.dropFirst(root.path.count + 1))] = try Data(contentsOf: file) }
        }
        return files
    }

    private func assertVariants(_ fixture: Fixture) throws {
        let store = fixture.variants
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.path).sorted(), ApplicationIconChoice.allCases.map { $0.rawValue + ".payload" }.sorted())
        for directory in [store.deletingLastPathComponent(), store] {
            let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
            XCTAssertEqual((attributes[.ownerAccountID] as? NSNumber)?.uint32Value, getuid())
        }
        var common: [[String: Data]] = []
        var metadata: [NSDictionary] = []
        for icon in ApplicationIconChoice.allCases {
            let choice = icon.rawValue, selected = icon.resource
            let payload = store.appendingPathComponent(choice + ".payload")
            XCTAssertFalse(payload.pathExtension == "app")
            let signature = try run("/usr/bin/codesign", ["--verify", "--strict", "--deep", "--all-architectures", payload.path], fixture: fixture)
            XCTAssertEqual(signature.0, 0, signature.1)
            let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: payload.appendingPathComponent("Contents/Info.plist")), options: [], format: nil) as? [String: Any])
            XCTAssertEqual(plist["CFBundleIconFile"] as? String, selected)
            metadata.append(plist.filter { $0.key != "CFBundleIconFile" } as NSDictionary)
            for notice in ["LICENSE", "THIRD_PARTY_NOTICES.md"] {
                XCTAssertEqual(try Data(contentsOf: payload.appendingPathComponent("Contents/Resources/" + notice)),
                               try Data(contentsOf: repository.appendingPathComponent(notice)),
                               "Every signed variant must contain the authoritative licensing notices")
            }
            var files = try tree(payload)
            files.removeValue(forKey: "Contents/Info.plist")
            files.removeValue(forKey: "Contents/MacOS/CodexUsage")
            common.append(files)
            let helper = payload.appendingPathComponent("Contents/Helpers/CodexUsageIconHelper")
            let detail = try run("/usr/bin/codesign", ["--display", "--verbose=4", helper.path], fixture: fixture)
            XCTAssertEqual(detail.0, 0, detail.1)
            XCTAssertTrue(detail.1.contains("Identifier=local.personal.CodexUsage.IconHelper"), detail.1)
            XCTAssertTrue(detail.1.contains("runtime"), detail.1)
            let parent = try run("/usr/bin/codesign", ["--display", "--verbose=4", payload.path], fixture: fixture)
            XCTAssertTrue(parent.1.contains("Identifier=local.personal.CodexUsage\n"), parent.1)
            XCTAssertTrue(parent.1.contains("runtime"), parent.1)
        }
        for index in 1..<ApplicationIconChoice.allCases.count {
            XCTAssertEqual(metadata[0], metadata[index])
            XCTAssertEqual(common[0], common[index], "All resources, helpers and resource seals must match across every variant")
        }
        let appTree = try tree(fixture.app)
        let info = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: fixture.plist), options: [], format: nil) as? [String: Any])
        let selected = try XCTUnwrap(info["CFBundleIconFile"] as? String)
        let choice = try XCTUnwrap(ApplicationIconChoice.allCases.first { $0.resource == selected }).rawValue
        XCTAssertEqual(appTree, try tree(store.appendingPathComponent(choice + ".payload")))
    }

    func testSignedPackagesIncludeAuthoritativeLicensingNotices() throws {
        let fixture = try fixture()
        try build([], fixture: fixture, icon: "TwinHorizonMidnight")
    }

    func testSignedBuildsSelectAllFourAndRetainPreviousPackagedChoice() throws {
        let fixture = try fixture()
        try build([], fixture: fixture, icon: "TwinHorizonMidnight")
        for choice in [ApplicationIconChoice.graphite, .lightFrosted, .boreal, .midnight] {
            try build(["--icon", choice.rawValue], fixture: fixture, icon: choice.resource)
            try build([], fixture: fixture, icon: choice.resource)
        }
    }

    func testFixedBuilderProtectsPrivateOutputAndRefusesExistingOrRacingPaths() throws {
        let fixture = try fixture()
        try build(["--icon", "boreal"], fixture: fixture, icon: "TwinHorizonBoreal")
        XCTAssertEqual(try fixture.swiftInvocations(), [
            ["build", "-c", "release"],
            ["build", "-c", "release", "--show-bin-path"],
        ])
        let privateOutput = fixture.root.appendingPathComponent("dist")
        let privateBefore = try tree(privateOutput)
        // The system executable in the private fixture includes arm64e rather than arm64.
        let source = fixture.root.appendingPathComponent("stub.c")
        try Data("int main(void) { return 0; }".utf8).write(to: source)
        let compile = try run("/usr/bin/clang", ["-arch", "arm64", source.path, "-o",
            fixture.build.appendingPathComponent("CodexUsage").path], fixture: fixture)
        try XCTSkipUnless(compile.0 == 0, "arm64 fixture compiler unavailable: \(compile.1)")
        let args = [fixture.root.appendingPathComponent("build-app.sh").path, "--fixed-icon"]
        let fixed = fixture.root.appendingPathComponent("dist-fixed")
        let sentinel = fixed.appendingPathComponent("sentinel")
        let race = try run("/bin/bash", args, fixture: fixture, overrides: ["ICON_TEST_CREATE_FIXED_OUTPUT": "1"])
        XCTAssertNotEqual(race.0, 0, race.1)
        XCTAssertTrue(race.1.contains("Fixed output already exists"), race.1)
        XCTAssertEqual(try String(contentsOf: sentinel, encoding: .utf8), "competing output")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixed.path), ["sentinel"])
        let marker = try Data(contentsOf: fixture.marker)
        let existing = try run("/bin/bash", args, fixture: fixture)
        XCTAssertNotEqual(existing.0, 0, existing.1)
        XCTAssertTrue(existing.1.contains("Fixed output already exists"), existing.1)
        XCTAssertEqual(try Data(contentsOf: fixture.marker), marker, "Refuse preexisting output before compilation")
        let moved = fixture.root.appendingPathComponent("retained-competitor")
        try FileManager.default.moveItem(at: fixed, to: moved)
        try FileManager.default.createSymbolicLink(at: fixed, withDestinationURL: moved)
        let linked = try run("/bin/bash", args, fixture: fixture)
        XCTAssertNotEqual(linked.0, 0, linked.1)
        XCTAssertTrue(linked.1.contains("Fixed output already exists"), linked.1)
        XCTAssertEqual(try Data(contentsOf: fixture.marker), marker)
        XCTAssertEqual(try String(contentsOf: moved.appendingPathComponent("sentinel"), encoding: .utf8),
                       "competing output")
        try FileManager.default.removeItem(at: fixed)

        let invocationsBefore = try fixture.swiftInvocations().count
        let success = try run("/bin/bash", args, fixture: fixture)
        XCTAssertEqual(success.0, 0, success.1)
        XCTAssertEqual(Array(try fixture.swiftInvocations().dropFirst(invocationsBefore)), [
            ["build", "-c", "release", "--arch", "arm64", "--product", "CodexUsage", "-Xlinker", "-S"],
            ["build", "-c", "release", "--arch", "arm64", "--show-bin-path"],
        ])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixed.path), ["QuotaTile.app"])
        let app = try XCTUnwrap(Bundle(url: fixed.appendingPathComponent("QuotaTile.app")))
        XCTAssertEqual(ApplicationPackageMode(bundle: app), .fixedIcon)
        XCTAssertEqual(app.bundleIdentifier, "io.github.romanmorin.quotatile")
        XCTAssertEqual(app.infoDictionary?["CFBundleName"] as? String, "QuotaTile")
        XCTAssertEqual(app.infoDictionary?["CFBundleDisplayName"] as? String, "QuotaTile")
        XCTAssertEqual(AppInfo.runtimeDisplay(bundle: app), AppInfo.display(bundle: app))
        XCTAssertEqual(AppInfo.applicationIconResource(bundle: app), "TwinHorizonMidnight")
        let resources = try XCTUnwrap(app.resourceURL)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: resources.path)),
                       ["TwinHorizonMidnight.icns", "CodexUsage_CodexUsage.bundle", "LICENSE", "THIRD_PARTY_NOTICES.md"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: app.bundleURL.appendingPathComponent("Contents/Helpers").path))
        let verification = try run("/usr/bin/codesign", ["--verify", "--strict", "--deep", "--all-architectures",
                                                      app.bundleURL.path], fixture: fixture)
        XCTAssertEqual(verification.0, 0, verification.1)
        let signature = try run("/usr/bin/codesign", ["-dvvv", app.bundleURL.path], fixture: fixture)
        XCTAssertEqual(signature.0, 0, signature.1)
        XCTAssertTrue(signature.1.contains("Identifier=io.github.romanmorin.quotatile\n"), signature.1)
        XCTAssertEqual(try tree(privateOutput), privateBefore)
    }

    func testLocalFixedTestBuildUsesSeparateBundleAndSigningIdentity() throws {
        let fixture = try fixture()
        let source = fixture.root.appendingPathComponent("stub.c")
        try Data("int main(void) { return 0; }".utf8).write(to: source)
        let compile = try run("/usr/bin/clang", ["-arch", "arm64", source.path, "-o",
            fixture.build.appendingPathComponent("CodexUsage").path], fixture: fixture)
        try XCTSkipUnless(compile.0 == 0, "arm64 fixture compiler unavailable: \(compile.1)")
        let builder = fixture.root.appendingPathComponent("build-app.sh").path
        let invalid = try run("/bin/bash", [builder, "--local-test"], fixture: fixture)
        XCTAssertNotEqual(invalid.0, 0)
        let result = try run("/bin/bash", [builder, "--fixed-icon", "--local-test"], fixture: fixture)
        XCTAssertEqual(result.0, 0, result.1)
        let app = try XCTUnwrap(Bundle(url: fixture.root.appendingPathComponent("dist-fixed/QuotaTile.app")))
        XCTAssertEqual(app.bundleIdentifier, "local.personal.CodexUsage.LocalTest")
        XCTAssertEqual(app.infoDictionary?["CFBundleDisplayName"] as? String, "QuotaTile Local Test")
        XCTAssertEqual(AppInfo.runtimeDisplay(bundle: app), "QuotaTile dev (local)")
        XCTAssertEqual(ApplicationPackageMode(bundle: app), .fixedIcon)
        let signature = try run("/usr/bin/codesign", ["-dvvv", app.bundleURL.path], fixture: fixture)
        XCTAssertEqual(signature.0, 0, signature.1)
        XCTAssertTrue(signature.1.contains("Identifier=local.personal.CodexUsage.LocalTest\n"), signature.1)
        let verification = try run("/usr/bin/codesign", ["--verify", "--strict", "--deep",
            "--all-architectures", app.bundleURL.path], fixture: fixture)
        XCTAssertEqual(verification.0, 0, verification.1)
    }

    func testOnlyExactFixedMarkerSkipsThePackagedStartupLease() throws {
        let fixture = try fixture()
        func bundle(_ marker: Any?) throws -> Bundle {
            let app = fixture.root.appendingPathComponent(UUID().uuidString + "/QuotaTile.app")
            let contents = app.appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            var info: [String: Any] = ["CFBundleIdentifier": "local.personal.CodexUsage", "CFBundlePackageType": "APPL"]
            info["QuotaTilePackageMode"] = marker
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
            return try XCTUnwrap(Bundle(url: app))
        }
        let fixed = try bundle("fixed-icon")
        let fixedParent = fixed.bundleURL.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: fixedParent.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixedParent.path) }
        let fixedMode = ApplicationPackageMode(bundle: fixed)
        XCTAssertEqual(fixedMode, .fixedIcon)
        XCTAssertNil(try fixedMode.acquireIconLease(for: fixed))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixedParent.appendingPathComponent(".CodexUsageIconSwitch.lock").path))

        for marker: Any? in [nil, "future-mode", "Fixed-Icon", true] {
            let guarded = try bundle(marker)
            let mode = ApplicationPackageMode(bundle: guarded)
            XCTAssertEqual(mode, .iconSwitching)
            let lease = try XCTUnwrap(mode.acquireIconLease(for: guarded))
            defer { lease.close() }
            XCTAssertThrowsError(try mode.acquireIconLease(for: guarded)) {
                XCTAssertEqual($0 as? IconSwitchError, .busy)
            }
        }
    }

    func testPartialNewStoreIsPreservedAndCompleteLegacyStoreCanUpgrade() throws {
        let fixture = try fixture()
        try build(["--icon", "light-frosted"], fixture: fixture, icon: "TwinHorizonLightFrosted")
        try FileManager.default.removeItem(at: fixture.variants.appendingPathComponent("graphite.payload"))
        let before = try tree(fixture.root.appendingPathComponent("dist"))
        let marker = try Data(contentsOf: fixture.marker)
        let partial = try run("/bin/bash", [fixture.root.appendingPathComponent("build-app.sh").path], fixture: fixture)
        XCTAssertNotEqual(partial.0, 0)
        XCTAssertEqual(try tree(fixture.root.appendingPathComponent("dist")), before)
        XCTAssertEqual(try Data(contentsOf: fixture.marker), marker, "Reject incomplete stores before building")
        try FileManager.default.removeItem(at: fixture.variants.appendingPathComponent("boreal.payload"))
        try build([], fixture: fixture, icon: "TwinHorizonLightFrosted")
    }

    func testRenamePreservesLegacyIconAndDoesNotReplaceLegacyAppOrVariants() throws {
        let fixture = try fixture()
        try build(["--icon", "light-frosted"], fixture: fixture, icon: "TwinHorizonLightFrosted")
        let legacy = fixture.root.appendingPathComponent("dist/Codex Usage.app")
        try FileManager.default.moveItem(at: fixture.app, to: legacy)
        let legacyTree = try tree(legacy)
        let legacyVariants = try tree(fixture.variants)
        let marker = try Data(contentsOf: fixture.marker)
        let collision = try run("/bin/bash", [fixture.root.appendingPathComponent("build-app.sh").path], fixture: fixture)
        XCTAssertNotEqual(collision.0, 0)
        XCTAssertTrue(collision.1.contains("distinct version/build"), collision.1)
        XCTAssertEqual(try Data(contentsOf: fixture.marker), marker, "Reject before building")
        XCTAssertEqual(try tree(legacy), legacyTree)
        XCTAssertEqual(try tree(fixture.variants), legacyVariants)

        let sourcePlist = fixture.root.appendingPathComponent("Resources/Info.plist")
        var info = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: sourcePlist), options: [], format: nil) as? [String: Any])
        info["CFBundleVersion"] = "999"
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: sourcePlist)
        let renamed = Fixture(root: fixture.root, build: fixture.build, marker: fixture.marker,
                              versionBuild: (info["CFBundleShortVersionString"] as? String ?? "") + "-999")
        try build([], fixture: renamed, icon: "TwinHorizonLightFrosted")
        XCTAssertEqual(try tree(legacy), legacyTree, "The transition source remains untouched")
        XCTAssertEqual(try tree(fixture.variants), legacyVariants, "Prior recovery remains usable")
        try build(["--icon", "midnight"], fixture: renamed, icon: "TwinHorizonMidnight")
        try build([], fixture: renamed, icon: "TwinHorizonMidnight")
    }

    func testHelpAndInvalidArgumentsNeverStartBuildOrChangeExistingPackage() throws {
        let fixture = try fixture()
        try build(["--icon", "light-frosted"], fixture: fixture, icon: "TwinHorizonLightFrosted")
        let plist = try Data(contentsOf: fixture.plist)
        let icon = try Data(contentsOf: fixture.app.appendingPathComponent("Contents/Resources/TwinHorizonLightFrosted.icns"))
        let marker = try Data(contentsOf: fixture.marker)
        let previousApp = try tree(fixture.app)
        let previousVariants = try tree(fixture.variants)
        for arguments in [["--icon"], ["--icon", "unapproved"], ["--icon", "../TwinHorizonMidnight"],
                          ["--icon", "midnight", "--icon", "light-frosted"], ["--unknown"]] {
            let result = try run("/bin/bash", [fixture.root.appendingPathComponent("build-app.sh").path] + arguments, fixture: fixture)
            XCTAssertEqual(result.0, 2, result.1)
            XCTAssertTrue(result.1.contains("Usage:"))
        }
        let help = try run("/bin/bash", [fixture.root.appendingPathComponent("build-app.sh").path, "--help"], fixture: fixture)
        XCTAssertEqual(help.0, 0)
        XCTAssertTrue(help.1.contains("midnight|light-frosted|boreal|graphite"))
        XCTAssertEqual(try Data(contentsOf: fixture.marker), marker)
        XCTAssertEqual(try Data(contentsOf: fixture.plist), plist)
        XCTAssertEqual(try Data(contentsOf: fixture.app.appendingPathComponent("Contents/Resources/TwinHorizonLightFrosted.icns")), icon)
        XCTAssertEqual(try tree(fixture.app), previousApp)
        XCTAssertEqual(try tree(fixture.variants), previousVariants)
    }

    func testUnrecognizedPreviousPackagedIconFallsBackToMidnight() throws {
        let fixture = try fixture()
        try FileManager.default.createDirectory(at: fixture.plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIconFile": "../Unapproved"], format: .xml, options: 0)
            .write(to: fixture.plist)
        try build([], fixture: fixture, icon: "TwinHorizonMidnight")
    }

    func testFailedSigningAndPublicationPreserveBothPreviousDestinations() throws {
        let fixture = try fixture()
        try build([], fixture: fixture, icon: "TwinHorizonMidnight")
        let previousApp = try tree(fixture.app)
        let previousVariants = try tree(fixture.variants)
        let signingFailure = try run("/bin/bash", [fixture.root.appendingPathComponent("build-app.sh").path, "--icon", "light-frosted"], fixture: fixture,
                                     overrides: ["CODE_SIGN_IDENTITY": "CodexUsage.MissingSyntheticIdentity." + UUID().uuidString,
                                                 "ICON_TEST_ASSERT_LEASE": "1"])
        XCTAssertNotEqual(signingFailure.0, 0, signingFailure.1)
        XCTAssertEqual(try tree(fixture.app), previousApp)
        XCTAssertEqual(try tree(fixture.variants), previousVariants)
        let helper = fixture.build.appendingPathComponent("CodexUsageIconHelper")
        let helperBytes = try Data(contentsOf: helper)
        try FileManager.default.removeItem(at: helper)
        let missingHelper = try run("/bin/bash", [fixture.root.appendingPathComponent("build-app.sh").path, "--icon", "light-frosted"], fixture: fixture)
        XCTAssertNotEqual(missingHelper.0, 0, missingHelper.1)
        XCTAssertTrue(missingHelper.1.contains("Missing CodexUsageIconHelper"))
        XCTAssertEqual(try tree(fixture.app), previousApp)
        XCTAssertEqual(try tree(fixture.variants), previousVariants)
        try helperBytes.write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        for destination in ["app", "variants"] {
            let failed = try run("/bin/bash", [fixture.root.appendingPathComponent("build-app.sh").path, "--icon", "light-frosted"], fixture: fixture,
                                 overrides: ["ICON_TEST_FAIL_PUBLISH": destination, "ICON_TEST_ASSERT_LEASE": "1"])
            XCTAssertNotEqual(failed.0, 0, failed.1)
            XCTAssertEqual(try tree(fixture.app), previousApp, destination)
            XCTAssertEqual(try tree(fixture.variants), previousVariants, destination)
        }
        let leaseChecks = try String(contentsOf: fixture.root.appendingPathComponent("lease-check-marker"), encoding: .utf8)
        XCTAssertTrue(leaseChecks.contains("swift\n"), leaseChecks)
        XCTAssertTrue(leaseChecks.contains("previous.app " + fixture.app.path), "Lease must remain held while restoring the previous app")
        XCTAssertTrue(leaseChecks.contains("previous-variants " + fixture.variants.path), "Lease must remain held while restoring the previous payload store")
        XCTAssertTrue(leaseChecks.contains("rm -rf " + fixture.root.appendingPathComponent("dist/.build-stage.").path),
                      "Lease must remain held through EXIT cleanup")
        try assertVariants(fixture)
    }

    func testBusyLeaseAndUnauthenticatedReentryCannotBuildOrPublishWithoutGUI() throws {
        let fixture = try fixture()
        try build([], fixture: fixture, icon: "TwinHorizonMidnight")
        let previousApp = try tree(fixture.app), previousVariants = try tree(fixture.variants)
        let marker = try Data(contentsOf: fixture.marker)
        let lockPath = fixture.root.appendingPathComponent("dist/.CodexUsageIconSwitch.lock").path
        let lock = open(lockPath, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        guard lock >= 0 else { return XCTFail("Cannot open the fixture's shared lease") }
        defer { Darwin.close(lock) }
        XCTAssertEqual(flock(lock, LOCK_EX | LOCK_NB), 0)
        // No fixture GUI is launched: this reproduces the helper-only handoff interval.
        let busy = try run("/bin/bash", [fixture.root.appendingPathComponent("build-app.sh").path, "--icon", "light-frosted"], fixture: fixture)
        XCTAssertNotEqual(busy.0, 0, busy.1)
        XCTAssertTrue(busy.1.contains("An application icon change or another build is in progress."), busy.1)
        let forged = try run("/bin/bash", [fixture.root.appendingPathComponent("build-app.sh").path], fixture: fixture,
                             overrides: ["CODEX_USAGE_BUILD_LEASE": "inherited"])
        XCTAssertNotEqual(forged.0, 0, forged.1)
        XCTAssertTrue(forged.1.contains("Invalid inherited build lease"), forged.1)
        let wrongFile = try run("/bin/bash", ["-c", """
            umask 077
            exec 198<> "$ICON_TEST_ROOT/unrelated-lock"
            exec 199< "$ICON_TEST_ROOT/dist"
            exec /bin/bash "$ICON_TEST_ROOT/build-app.sh"
            """], fixture: fixture, overrides: ["CODEX_USAGE_BUILD_LEASE": "inherited"])
        XCTAssertNotEqual(wrongFile.0, 0, wrongFile.1)
        XCTAssertTrue(wrongFile.1.contains("Invalid inherited build lease"), wrongFile.1)
        for (arguments, status) in [(["--help"], Int32(0)), (["--icon", "unknown"], Int32(2))] {
            let result = try run("/bin/bash", [fixture.root.appendingPathComponent("build-app.sh").path] + arguments, fixture: fixture)
            XCTAssertEqual(result.0, status, result.1)
        }
        XCTAssertEqual(try Data(contentsOf: fixture.marker), marker)
        XCTAssertEqual(try tree(fixture.app), previousApp)
        XCTAssertEqual(try tree(fixture.variants), previousVariants)
    }

    func testRejectsLinkedOrUnsafeSharedLockWithoutBuildOrDestinationMutation() throws {
        let fixture = try fixture()
        try build([], fixture: fixture, icon: "TwinHorizonMidnight")
        let app = try tree(fixture.app), variants = try tree(fixture.variants)
        let marker = try Data(contentsOf: fixture.marker)
        let lock = fixture.root.appendingPathComponent("dist/.CodexUsageIconSwitch.lock")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: lock.path)
        let unsafe = try run("/bin/bash", [fixture.root.appendingPathComponent("build-app.sh").path], fixture: fixture)
        XCTAssertNotEqual(unsafe.0, 0, unsafe.1)
        XCTAssertTrue(unsafe.1.contains("Unsafe application icon-change lock"), unsafe.1)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: lock.path)
        let retained = fixture.root.appendingPathComponent("retained-lock")
        try FileManager.default.moveItem(at: lock, to: retained)
        try FileManager.default.createSymbolicLink(at: lock, withDestinationURL: retained)
        let linked = try run("/bin/bash", [fixture.root.appendingPathComponent("build-app.sh").path], fixture: fixture)
        XCTAssertNotEqual(linked.0, 0, linked.1)
        XCTAssertTrue(linked.1.contains("Unsafe application icon-change lock"), linked.1)
        XCTAssertEqual(try Data(contentsOf: fixture.marker), marker)
        XCTAssertEqual(try tree(fixture.app), app)
        XCTAssertEqual(try tree(fixture.variants), variants)
    }

    func testRejectsLinkedOrPublicVariantStoreWithoutBuildOrMutation() throws {
        let fixture = try fixture()
        try build([], fixture: fixture, icon: "TwinHorizonMidnight")
        let app = try tree(fixture.app)
        let payloads = try tree(fixture.variants)
        let marker = try Data(contentsOf: fixture.marker)
        let root = fixture.variants.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        let publicStore = try run("/bin/bash", [fixture.root.appendingPathComponent("build-app.sh").path], fixture: fixture)
        XCTAssertNotEqual(publicStore.0, 0, publicStore.1)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        let retained = fixture.root.appendingPathComponent("retained-variants")
        try FileManager.default.moveItem(at: root, to: retained)
        try FileManager.default.createSymbolicLink(at: root, withDestinationURL: retained)
        let linkedStore = try run("/bin/bash", [fixture.root.appendingPathComponent("build-app.sh").path], fixture: fixture)
        XCTAssertNotEqual(linkedStore.0, 0, linkedStore.1)
        XCTAssertEqual(try Data(contentsOf: fixture.marker), marker)
        XCTAssertEqual(try tree(fixture.app), app)
        XCTAssertEqual(try tree(retained.appendingPathComponent(fixture.variants.lastPathComponent)), payloads)
    }

    func testResourceValidationRejectsUnknownMissingCorruptOrWrongSelectedIcon() throws {
        let fixture = try fixture()
        func resourceBundle(selected: String?, resource: String?, corrupt: Bool = false) throws -> Bundle {
            let app = fixture.root.appendingPathComponent(UUID().uuidString + ".app")
            let resources = app.appendingPathComponent("Contents/Resources")
            try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
            var plist: [String: Any] = ["CFBundleIdentifier": "local.synthetic.IconResource." + UUID().uuidString, "CFBundlePackageType": "APPL"]
            if let selected { plist["CFBundleIconFile"] = selected }
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                .write(to: app.appendingPathComponent("Contents/Info.plist"))
            if let resource {
                let data = corrupt ? Data("invalid icon".utf8) : try Data(contentsOf: repository.appendingPathComponent("Resources/AppIcons/" + resource + ".icns"))
                try data.write(to: resources.appendingPathComponent(resource + ".icns"))
            }
            return try XCTUnwrap(Bundle(url: app))
        }
        for name in ApplicationIconChoice.allCases.map(\.resource) {
            let valid = try resourceBundle(selected: name, resource: name)
            XCTAssertEqual(AppInfo.applicationIconResource(bundle: valid), name)
            XCTAssertTrue(AppInfo.validApplicationIcon(bundle: valid))
            XCTAssertFalse(AppInfo.validApplicationIcon(bundle: try resourceBundle(selected: name, resource: nil)))
            XCTAssertFalse(AppInfo.validApplicationIcon(bundle: try resourceBundle(selected: name, resource: name, corrupt: true)))
        }
        for name in [nil, "Unapproved", "../TwinHorizonMidnight", "TwinHorizonMidnight.icns"] {
            let unknown = try resourceBundle(selected: name, resource: "TwinHorizonMidnight")
            XCTAssertNil(AppInfo.applicationIconResource(bundle: unknown))
            XCTAssertFalse(AppInfo.validApplicationIcon(bundle: unknown))
        }
        XCTAssertFalse(AppInfo.validApplicationIcon(bundle: try resourceBundle(selected: "TwinHorizonLightFrosted", resource: "TwinHorizonMidnight")))
    }
}
