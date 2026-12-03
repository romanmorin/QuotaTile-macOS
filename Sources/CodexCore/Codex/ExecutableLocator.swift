import Foundation
import Darwin
import Security

public enum ExecutableLocator {
    private static let chatGPTBundle = "/Applications/ChatGPT.app"
    private static let bundledCLI = chatGPTBundle + "/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
    public static let candidates = [
        "/Applications/Codex.app/Contents/Resources/codex",
        chatGPTBundle + "/Contents/Resources/codex",
        bundledCLI,
        "/opt/homebrew/bin/codex",
        "/usr/local/bin/codex"
    ]

    public static func isSafe(_ url: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().path
        let roots = ["/Applications/", "/opt/homebrew/", "/usr/local/"]
        guard roots.contains(where: { path.hasPrefix($0) }), FileManager.default.isExecutableFile(atPath: path),
              let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let permissions = attributes[.posixPermissions] as? NSNumber else { return false }
        guard permissions.intValue & 0o002 == 0 else { return false }
        return url.path != bundledCLI || isVerifiedBundledCLI(url)
    }

    public static func locate() throws -> URL {
        // Fixed roots deliberately exclude shell scripts and arbitrary PATH entries.
        try locate(in: candidates, isSafe: isSafe)
    }

    enum CandidatePresence { case missing, present, inaccessible }

    static func candidatePresence(_ url: URL) -> CandidatePresence {
        var metadata = stat()
        if lstat(url.path, &metadata) == 0 { return .present }
        return errno == ENOENT || errno == ENOTDIR ? .missing : .inaccessible
    }

    static func locate(in paths: [String],
                       presence: (URL) -> CandidatePresence = candidatePresence,
                       isSafe: (URL) -> Bool) throws -> URL {
        var rejectedCandidate = false
        for path in paths {
            let url = URL(fileURLWithPath: path)
            switch presence(url) {
            case .missing: continue
            case .inaccessible: rejectedCandidate = true
            case .present:
                if isSafe(url) { return url.resolvingSymlinksInPath() }
                rejectedCandidate = true
            }
        }
        throw rejectedCandidate ? ClientError.untrusted : ClientError.notFound
    }

    private static func isVerifiedBundledCLI(_ executable: URL) -> Bool {
        let bundle = URL(fileURLWithPath: chatGPTBundle).resolvingSymlinksInPath()
        let cliBundle = bundle.appendingPathComponent("Contents/Resources/codex-cli/CodexCLI.app").resolvingSymlinksInPath()
        guard bundle.path.hasPrefix("/Applications/"),
              isContainedBundledCLI(executable, bundle: bundle) else { return false }
        return hasValidSignature(bundle, identifier: "com.openai.codex") &&
            hasValidSignature(cliBundle, identifier: "codex")
    }

    static func isContainedBundledCLI(_ executable: URL, bundle: URL) -> Bool {
        let resolvedBundle = bundle.resolvingSymlinksInPath()
        let cliBundle = resolvedBundle.appendingPathComponent("Contents/Resources/codex-cli/CodexCLI.app").resolvingSymlinksInPath()
        let resolvedExecutable = executable.resolvingSymlinksInPath()
        guard cliBundle.path.hasPrefix(resolvedBundle.path + "/Contents/Resources/"),
              resolvedExecutable.path == cliBundle.appendingPathComponent("Contents/MacOS/codex").resolvingSymlinksInPath().path,
              resolvedExecutable.path.hasPrefix(cliBundle.path + "/Contents/MacOS/") else { return false }
        return true
    }

    private static func hasValidSignature(_ bundle: URL, identifier: String) -> Bool {
        let requirementText = "identifier \"\(identifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"2DC432GLL2\""
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(requirementText as CFString, SecCSFlags(), &requirement) == errSecSuccess,
              let requirement else { return false }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundle as CFURL, SecCSFlags(), &code) == errSecSuccess,
              let code else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess
    }
}
