import XCTest
@testable import CodexCore

final class ProtocolTests: XCTestCase {
    func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }
    func usage(_ name: String) throws -> UsageResponse { try RPC.decode(UsageResponse.self, data: fixture(name)) }
    func testDiagnosticIdentifiersRedactSensitiveFormats() {
        XCTAssertEqual(DiagnosticSanitizer.identifier("fixture@example.invalid"), "Unavailable / redacted")
        XCTAssertEqual(DiagnosticSanitizer.identifier("plan\nAuthorization: secret"), "Unavailable / redacted")
        XCTAssertEqual(DiagnosticSanitizer.identifier("future_plan"), "future_plan")
        XCTAssertEqual(DiagnosticSanitizer.identifier(String(repeating: "a", count: 61)), "Unavailable / redacted")
    }
    func testAccountPlan() throws { XCTAssertEqual(try RPC.decode(AccountResponse.self, data: fixture("account")).account?.planType, "plus") }
    func testUnknownPlan() throws { XCTAssertEqual(try RPC.decode(AccountResponse.self, data: fixture("unknown-plan")).account?.planType, "future_plan") }
    func testSignedOut() throws { XCTAssertNil(try RPC.decode(AccountResponse.self, data: fixture("signed-out")).account) }
    func testAPIKey() throws { XCTAssertEqual(try RPC.decode(AccountResponse.self, data: fixture("api-key")).account?.type, "apiKey") }
    func testOneWindow() throws { let u = try usage("one-window"); XCTAssertEqual(u.main?.windows.count, 1); XCTAssertEqual(u.main?.primary?.remaining, 83) }
    func testTwoWindows() throws { let u = try usage("two-windows"); XCTAssertEqual(u.main?.windows.count, 2); XCTAssertEqual(u.main?.secondary?.remaining, 61); XCTAssertEqual(u.main?.secondary?.label, "Weekly limit") }
    func testNullSecondary() throws { XCTAssertEqual(try usage("null-secondary").main?.windows.count, 1) }
    func testUnknownDuration() throws { XCTAssertEqual(try usage("unknown-duration").main?.primary?.label, "77-minute limit") }
    func testCredits() throws { let c = try usage("credits").main?.credits; XCTAssertEqual(c?.visible, true); XCTAssertEqual(c?.balance, "12.34") }
    func testNoCredits() throws { XCTAssertEqual(try usage("no-credits").main?.credits?.visible, false); XCTAssertNil(try usage("one-window").main?.credits) }
    func testUnlimitedCredits() throws { XCTAssertEqual(try usage("unlimited").main?.credits?.unlimited, true) }
    func testResetCredits() throws { XCTAssertEqual(try usage("reset-credits").rateLimitResetCredits?.availableCount, 3) }
    func testMalformedPercentIsNotAQuotaMeasurement() throws {
        let usage = try usage("malformed-percent")
        XCTAssertEqual(usage.main?.primary?.usedPercent, -20)
        XCTAssertNil(usage.main?.primary?.remaining)
        XCTAssertNil(usage.main?.secondary?.remaining)
        XCTAssertFalse(usage.hasKnownUsage)
    }
    func testMissingReset() throws { XCTAssertNil(try usage("missing-reset").main?.primary?.resetDate) }
    func testMissingPercentageIsNotOneHundred() throws { XCTAssertNil(try usage("missing-percentage").main?.primary?.remaining) }
    func testExtraFields() throws { XCTAssertEqual(try usage("extra-fields").main?.primary?.remaining, 88) }
    func testMultipleBuckets() throws { let u = try usage("multiple-buckets"); XCTAssertEqual(u.buckets.map(\.id), ["codex", "future"]); XCTAssertEqual(u.main?.primary?.remaining, 97) }
    func testMissingUsageEnvelopeRejected() throws { XCTAssertThrowsError(try usage("no-limits")) }
    func testExplicitNoWindows() throws {
        let result = try usage("unavailable-windows")
        XCTAssertFalse(result.hasKnownUsage)
        XCTAssertTrue(result.main?.windows.isEmpty == true)
    }
    func testMapWithoutCodexDrivesBothMenuAndDetails() throws {
        let data = Data(#"{"rateLimits":{"primary":{"usedPercent":99}},"rateLimitsByLimitId":{"z":{"primary":{"usedPercent":20}},"a":{"primary":{"usedPercent":10}}}}"#.utf8)
        let usage = try RPC.decode(UsageResponse.self, data: data)
        XCTAssertEqual(usage.buckets.map(\.id), ["a", "z"])
        XCTAssertEqual(usage.main?.primary?.remaining, 90)
        XCTAssertEqual(usage.main?.primary?.remaining, usage.buckets.first?.value.primary?.remaining)
    }
    func testEmptyAndNullMapPreserveLegacyFallback() throws {
        for map in ["{}", "null"] {
            let usage = try RPC.decode(UsageResponse.self, data: Data("{\"rateLimitsByLimitId\":\(map),\"rateLimits\":{\"primary\":{\"usedPercent\":4}}}".utf8))
            XCTAssertEqual(usage.buckets.count, 1)
            XCTAssertEqual(usage.main?.primary?.remaining, 96)
        }
    }
    func testMissingEnvelopeIsMalformedButExplicitUnavailableIsValid() throws {
        for payload in ["{}", #"{"futureField":true}"#] {
            XCTAssertThrowsError(try RPC.decode(UsageResponse.self, data: Data(payload.utf8)))
        }
        XCTAssertThrowsError(try RPC.decode(AccountResponse.self, data: Data("{}".utf8)))
        for payload in [#"{"rateLimits":null}"#, #"{"rateLimits":{}}"#, #"{"rateLimits":{"primary":null,"secondary":null}}"#, #"{"rateLimitResetCredits":{"availableCount":3}}"#] {
            XCTAssertFalse(try RPC.decode(UsageResponse.self, data: Data(payload.utf8)).hasKnownUsage)
        }
    }
    func testRestrictionScopeFollowsTheNormalizedMap() throws {
        for suffix in ["", #","rateLimitsByLimitId":null"#, #","rateLimitsByLimitId":{}"#] {
            let json = #"{"ordinaryUsageAllowed":null,"rateLimits":{"spendControlReached":true}\#(suffix)}"#
            let response = try RPC.decode(UsageResponse.self, data: Data(json.utf8))
            XCTAssertNil(response.ordinaryUsageAllowed)
            XCTAssertEqual(response.main?.spendControlReached, true)
            XCTAssertFalse(response.hasKnownUsage)
        }
        let json = #"""
        {"rateLimits":{"spendControlReached":false},"spendControlReached":false,
         "rateLimitsByLimitId":{"z":{"spendControlReached":null},
         "a":{"spendControlReached":true,"ordinaryUsageAllowed":false,"futureField":{}}}}
        """#
        let response = try RPC.decode(UsageResponse.self, data: Data(json.utf8))
        XCTAssertNil(response.ordinaryUsageAllowed)
        XCTAssertEqual(response.buckets.map(\.id), ["a", "z"])
        XCTAssertEqual(response.main?.spendControlReached, true)
        XCTAssertNil(response.buckets.last?.value.spendControlReached)
    }

    func testMalformedRestrictionFlagsRejectTheEntireRead() {
        for bad in ["0", "1", #""false""#, "[]", #"{"detail":"sensitive"}"#] {
            for json in [
                #"{"rateLimits":{},"ordinaryUsageAllowed":\#(bad)}"#,
                #"{"rateLimits":{"spendControlReached":\#(bad)}}"#,
                #"{"rateLimitsByLimitId":{"codex":{},"other":{"spendControlReached":\#(bad)}}}"#
            ] {
                XCTAssertThrowsError(try RPC.decode(UsageResponse.self, data: Data(json.utf8))) {
                    guard case .malformed? = $0 as? ClientError else { return XCTFail("Expected sanitized parse failure") }
                }
            }
        }
    }
    func testServerErrorSanitized() throws {
        XCTAssertThrowsError(try RPC.response(fixture("server-error"), id: 3)) { error in
            XCTAssertFalse(error.localizedDescription.contains("SENSITIVE")); XCTAssertTrue(error.localizedDescription.contains("-32000"))
        }
    }
    func testUnsupportedProtocol() throws { XCTAssertThrowsError(try RPC.response(fixture("unsupported"), id: 3)) { XCTAssertEqual(($0 as? ClientError)?.localizedDescription, ClientError.unsupported.localizedDescription) } }
    func testMalformedJSON() throws { XCTAssertThrowsError(try RPC.response(fixture("malformed"), id: 3)) }
    func testNotificationIgnored() throws { XCTAssertNil(try RPC.response(Data("{\"method\":\"account/rateLimits/updated\",\"params\":{}}".utf8), id: 3)) }
    func testMismatchedIDIgnored() throws { XCTAssertNil(try RPC.response(Data("{\"id\":4,\"result\":{}}".utf8), id: 3)) }
    func testBooleanAndNonmatchingResponseIDsCannotSatisfyNumericRequest() throws {
        for literal in ["true", "false", "\"1\"", "null", "[]", "{}", "1.5", "2"] {
            let data = Data("{\"id\":\(literal),\"result\":{\"accepted\":false}}".utf8)
            XCTAssertNil(try RPC.response(data, id: 1), "Unexpected match for JSON id \(literal)")
        }
        let result = try XCTUnwrap(RPC.response(Data(#"{"id":1,"result":{"accepted":true}}"#.utf8), id: 1))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: result) as? [String: Bool], ["accepted": true])
    }
    func testTemporaryExecutableRejected() { XCTAssertFalse(ExecutableLocator.isSafe(URL(fileURLWithPath: "/tmp/codex"))) }
    func testCurrentBundledExecutableIsAFixedCandidate() {
        XCTAssertTrue(ExecutableLocator.candidates.contains(
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"))
    }
    func testExecutableDiscoveryDistinguishesMissingAndRejectedCandidates() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let candidate = directory.appendingPathComponent("Codex CLI")
        XCTAssertThrowsError(try ExecutableLocator.locate(in: [candidate.path], isSafe: { _ in true })) {
            XCTAssertEqual(($0 as? ClientError)?.localizedDescription, ClientError.notFound.localizedDescription)
        }
        XCTAssertTrue(FileManager.default.createFile(atPath: candidate.path, contents: Data()))
        XCTAssertThrowsError(try ExecutableLocator.locate(in: [candidate.path], isSafe: { _ in false })) {
            XCTAssertEqual(($0 as? ClientError)?.localizedDescription, ClientError.untrusted.localizedDescription)
        }
        XCTAssertEqual(try ExecutableLocator.locate(in: [candidate.path], isSafe: { _ in true }), candidate)
    }
    func testInaccessibleCandidateDoesNotBecomeInstallPrompt() {
        let candidate = "/Applications/ChatGPT.app/Contents/Resources/codex"
        XCTAssertThrowsError(try ExecutableLocator.locate(in: [candidate],
                                                            presence: { _ in .inaccessible },
                                                            isSafe: { _ in true })) {
            XCTAssertEqual(($0 as? ClientError)?.localizedDescription, ClientError.untrusted.localizedDescription)
        }
    }
    func testDiscoveryRetriesAfterCandidateBecomesUsable() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let candidate = directory.appendingPathComponent("codex")
        XCTAssertTrue(FileManager.default.createFile(atPath: candidate.path, contents: Data()))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: candidate.path)
        let executable = { (url: URL) in FileManager.default.isExecutableFile(atPath: url.path) }
        XCTAssertThrowsError(try ExecutableLocator.locate(in: [candidate.path], isSafe: executable))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: candidate.path)
        XCTAssertEqual(try ExecutableLocator.locate(in: [candidate.path], isSafe: executable), candidate)
    }
    func testBundledExecutableAllowsInternalLinkButRejectsEscape() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bundle = directory.appendingPathComponent("ChatGPT.app")
        let macOS = bundle.appendingPathComponent("Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let target = macOS.appendingPathComponent("real-codex")
        XCTAssertTrue(FileManager.default.createFile(atPath: target.path, contents: Data()))
        let candidate = macOS.appendingPathComponent("codex")
        try FileManager.default.createSymbolicLink(at: candidate, withDestinationURL: target)
        XCTAssertTrue(ExecutableLocator.isContainedBundledCLI(candidate, bundle: bundle))
        try FileManager.default.removeItem(at: candidate)
        let escape = directory.appendingPathComponent("other-codex")
        XCTAssertTrue(FileManager.default.createFile(atPath: escape.path, contents: Data()))
        try FileManager.default.createSymbolicLink(at: candidate, withDestinationURL: escape)
        XCTAssertFalse(ExecutableLocator.isContainedBundledCLI(candidate, bundle: bundle))
    }
}
